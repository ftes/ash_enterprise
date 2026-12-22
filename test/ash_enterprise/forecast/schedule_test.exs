defmodule AshEnterprise.Forecast.ScheduleTest do
  @moduledoc """
  The weekly schedule (ADR 0098, amendment of 2026-12-13): each organization's active specs
  get one run a week from the runner, each run gets its review when its window has closed, a
  repeat makes nothing, and one organization's failure is its own. SYNTHETIC data.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Accounts.Team
  alias AshEnterprise.Bpmn.{Instance, ProcessEvent}
  alias AshEnterprise.Forecast
  alias AshEnterprise.Forecast.{ForecastSpec, Runner, Schedule, ScheduleWorker}
  alias AshEnterprise.Platform.SystemActor
  alias Ecto.Adapters.SQL

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    now = DateTime.utc_now()
    %{now: now, cutoff: Schedule.cutoff(now)}
  end

  describe "the cutoff" do
    test "is the latest Monday at midnight UTC, whenever in the week it is asked" do
      monday = ~U[2026-03-02 00:00:00.000000Z]

      for now <- [monday, ~U[2026-03-04 13:14:15.000000Z], ~U[2026-03-08 23:59:59.999999Z]],
          do: assert(Schedule.cutoff(now) == monday)

      assert Schedule.cutoff(~U[2026-03-01 23:59:59.999999Z]) == ~U[2026-02-23 00:00:00.000000Z]
    end
  end

  describe "issuing" do
    test "one run per organization and spec, at this week's cutoff, by the runner", ctx do
      [one, two, none] = for _ <- 1..3, do: tenant!()
      specs = for who <- [one, two], do: spec!(who)
      second = spec!(one, %{key: "teams.open_case.success_14d", horizon_days: 14})
      retired = spec!(one, %{key: "teams.retired", status: :retired})
      history!(one, ctx.cutoff)

      assert %{issues: 3, reviews: 0} = tick!()
      assert %{success: 3, failure: 0} = drain!()

      runs = Enum.flat_map([one, two], &runs/1)
      assert Enum.sort(Enum.map(runs, & &1.spec_id)) == Enum.sort(ids([second | specs]))
      refute retired.id in Enum.map(runs, & &1.spec_id)
      assert runs(none) == []

      for run <- runs do
        assert run.as_known_at == ctx.cutoff
        assert run.scheduled
        assert run.model == Runner.baseline_model()
      end

      # The same answer the runner gives, and the one organization's history is its own.
      [spec | _] = specs
      made = Enum.find(runs, &(&1.spec_id == spec.id))
      assert made.run_digest == Runner.issue(spec, ctx.cutoff, tenant: one.tenant).run_digest
      assert made.result["sample_size"] == 3
      assert [%{abstention: :feature_unavailable}] = runs(two)

      # Every later tick of the week finds them made.
      assert %{issues: 0, reviews: 0} = tick!()
    end

    test "a second delivery, a retry and a race make one run", ctx do
      who = tenant!()
      spec = spec!(who)
      args = issue_args(who, spec, ctx.cutoff)

      for _ <- 1..3, do: assert(:ok = perform_job(ScheduleWorker, args))
      assert [run] = runs(who)

      # Past the look, the database refuses the second.
      assert_raise Ash.Error.Invalid, fn ->
        Runner.issue(spec, ctx.cutoff, tenant: who.tenant, scheduled: true)
      end

      assert [^run] = runs(who)

      # A person asking again is not the schedule, and is not refused.
      again = Runner.issue(spec, ctx.cutoff, tenant: who.tenant)
      refute again.scheduled
      assert length(runs(who)) == 2
    end

    test "ticks do not queue what is already waiting" do
      spec!(tenant!())
      for _ <- 1..2, do: assert(%{issues: 1} = tick!())
      assert [_one] = all_enqueued(worker: ScheduleWorker)
    end

    test "a week that has passed is not issued, and no other cutoff is", ctx do
      who = tenant!()
      spec = spec!(who)

      for cutoff <- [
            DateTime.add(ctx.cutoff, -7, :day),
            DateTime.add(ctx.cutoff, 7, :day),
            DateTime.add(ctx.cutoff, 1, :hour)
          ],
          do: assert({:cancel, _} = perform_job(ScheduleWorker, issue_args(who, spec, cutoff)))

      assert runs(who) == []

      # A late day of the week keeps the week's cutoff.
      sunday = DateTime.add(ctx.cutoff, 6, :day)
      opts = [tenant: who.tenant, now: sunday]
      assert {:ok, %{as_known_at: at}} = Schedule.issue(spec.id, ctx.cutoff, opts)
      assert at == ctx.cutoff
    end

    test "nor is one whose window has already closed", ctx do
      who = tenant!()
      spec = spec!(who, %{horizon_days: 2})
      thursday = DateTime.add(ctx.cutoff, 3, :day)

      assert :not_due = Schedule.issue(spec.id, ctx.cutoff, tenant: who.tenant, now: thursday)
      assert runs(who) == []
    end

    test "a spec retired since, or another organization's, gets nothing", ctx do
      [who, other] = [tenant!(), tenant!()]
      spec = spec!(who)

      assert {:cancel, _} = perform_job(ScheduleWorker, issue_args(other, spec, ctx.cutoff))

      spec
      |> Ash.Changeset.for_update(:retire, %{}, actor: SystemActor.process(), tenant: who.tenant)
      |> Ash.update!()

      assert {:cancel, _} = perform_job(ScheduleWorker, issue_args(who, spec, ctx.cutoff))
      assert runs(who) ++ runs(other) == []
    end
  end

  describe "reviewing" do
    test "a run is reviewed once, when its window has closed and not before", ctx do
      who = tenant!()
      spec = spec!(who, %{horizon_days: 7})
      closed = DateTime.add(ctx.cutoff, -7, :day)
      open = history!(who, closed)
      event!(who, open, :instance_completed, DateTime.add(closed, 2, :day))

      history!(who, ctx.cutoff)

      run = Runner.issue(spec, closed, tenant: who.tenant)
      still_open = Runner.issue(spec, ctx.cutoff, tenant: who.tenant)
      refute still_open.abstention

      # Nothing had started by then, so this one abstained: there is nothing to observe.
      abstained = Runner.issue(spec, DateTime.add(closed, -90, :day), tenant: who.tenant)
      assert abstained.abstention

      due = DateTime.add(closed, 7, :day)
      assert Schedule.reviews_due(DateTime.add(due, -1, :microsecond)) == []
      assert Schedule.reviews_due(due) == [{who.tenant, run.id}]

      assert %{state: :unreviewed} = at(who, closed)
      assert %{reviews: 1} = tick!()
      drain!()
      assert %{state: :scored} = at(who, closed)

      args = %{"organization" => who.tenant, "run_id" => run.id}
      assert :ok = perform_job(ScheduleWorker, args)
      assert [review] = reviews(who)
      assert review.run_id == run.id
      assert review.outcomes["completed"] == [open.id]

      for early <- [still_open, abstained] do
        args = %{"organization" => who.tenant, "run_id" => early.id}
        assert {:cancel, _} = perform_job(ScheduleWorker, args)
      end

      assert [^review] = reviews(who)
    end

    test "one that cannot be reviewed stays unreviewed, and stops nobody else's", ctx do
      [broken, sound] = [tenant!(), tenant!()]
      closed = DateTime.add(ctx.cutoff, -7, :day)

      [bad, good] =
        for who <- [broken, sound] do
          spec = spec!(who)
          history!(who, closed)
          Runner.issue(spec, closed, tenant: who.tenant)
        end

      # An answer that names no case cannot be followed.
      SQL.query!(AshEnterprise.Repo, "UPDATE forecast_runs SET result = '{}' WHERE id = $1", [
        Ecto.UUID.dump!(bad.id)
      ])

      # And this week's runs of the same two organizations are made beside them.
      assert %{issues: 2, reviews: 2} = tick!()
      assert %{success: 3, failure: 1} = drain!()

      assert reviews(broken) == []
      assert [%{run_id: id}] = reviews(sound)
      assert id == good.id
      assert %{state: :unreadable} = at(broken, closed)
      assert %{state: :scored} = at(sound, closed)
      assert [_, _] = runs(broken)

      # It is still due: the next tick after its job is given up asks again.
      assert {broken.tenant, bad.id} in Schedule.reviews_due(ctx.now)
    end

    test "another organization's run is not reviewed", ctx do
      [who, other] = [tenant!(), tenant!()]
      closed = DateTime.add(ctx.cutoff, -7, :day)
      spec = spec!(who)
      history!(who, closed)
      run = Runner.issue(spec, closed, tenant: who.tenant)

      args = %{"organization" => other.tenant, "run_id" => run.id}
      assert {:cancel, _} = perform_job(ScheduleWorker, args)
      assert reviews(who) ++ reviews(other) == []
    end
  end

  test "the schedule is on the crontab, every day" do
    crontab =
      :ash_enterprise
      |> Application.fetch_env!(Oban)
      |> Keyword.fetch!(:plugins)
      |> Enum.find_value(fn
        {Oban.Plugins.Cron, opts} -> opts[:crontab]
        _other -> nil
      end)

    assert {"50 4 * * *", ScheduleWorker} = List.keyfind(crontab, ScheduleWorker, 1)
  end

  defp tick! do
    assert {:ok, counts} = perform_job(ScheduleWorker, %{})
    counts
  end

  defp drain!, do: Oban.drain_queue(queue: :default)

  defp issue_args(who, spec, cutoff) do
    %{
      "organization" => who.tenant,
      "spec_id" => spec.id,
      "cutoff" => DateTime.to_iso8601(cutoff)
    }
  end

  defp runs(who), do: Forecast.list_forecast_runs!(machinery(who))
  defp reviews(who), do: Forecast.list_forecast_reviews!(machinery(who))
  defp machinery(who), do: [actor: SystemActor.process(), tenant: who.tenant]
  defp ids(records), do: Enum.map(records, & &1.id)

  # What the administrator reads of the run at one cutoff.
  defp at(who, cutoff) do
    [%{cutoffs: cutoffs}] =
      Forecast.list_track_records!("teams.open_case.success_7d",
        actor: who.actor,
        tenant: who.tenant
      )

    Enum.find(cutoffs, &(&1.as_known_at == cutoff))
  end

  defp spec!(who, attrs \\ %{}) do
    ForecastSpec
    |> Ash.Changeset.for_create(
      :declare,
      Map.merge(
        %{
          key: "teams.open_case.success_7d",
          question: "Will an open case reach terminal success within 7 days?",
          subject_type: "AshEnterprise.Accounts.Team",
          minimum_cases: 3
        },
        attrs
      )
    )
    |> Ash.create!(tenant: who.tenant, authorize?: false)
  end

  # Three cases that finished long before `cutoff`, and the one open at it, which is returned.
  defp history!(who, cutoff) do
    definition = definition!(who.tenant)

    for _ <- 1..3 do
      done = instance!(who, definition)
      event!(who, done, :instance_started, DateTime.add(cutoff, -40, :day))
      event!(who, done, :instance_completed, DateTime.add(cutoff, -36, :day))
    end

    open = instance!(who, definition)
    event!(who, open, :instance_started, DateTime.add(cutoff, -2, :day))
    open
  end

  # A process instance about a new team, which an administrator may read.
  defp instance!(who, definition) do
    team =
      Team
      |> Ash.Changeset.for_create(:create, %{
        name: "Team #{System.unique_integer([:positive])}",
        owning_business_unit_id: who.user.owning_business_unit_id
      })
      |> Ash.create!(tenant: who.tenant, actor: SystemActor.seed(), authorize?: false)

    Instance
    |> Ash.Changeset.for_create(:create, %{
      subject_type: to_string(Team),
      subject_id: team.id,
      execution_context: :live,
      definition_id: definition.id
    })
    |> Ash.create!(tenant: who.tenant, authorize?: false)
  end

  defp definition!(tenant) do
    AshEnterprise.Bpmn.Definition
    |> Ash.Changeset.for_create(:create, %{
      key: "forecast_schedule_#{System.unique_integer([:positive])}",
      name: "Forecast schedule",
      xml:
        ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
          ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:forecast-schedule">) <>
          ~S(<process id="forecast_schedule" isExecutable="true">) <>
          ~S(<startEvent id="start"/><endEvent id="end"/>) <>
          ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
          ~S(</process></definitions>)
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp event!(who, instance, kind, at) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind})
    |> Ash.Changeset.force_change_attribute(:recorded_at, at)
    |> Ash.create!(tenant: who.tenant, authorize?: false)
  end
end
