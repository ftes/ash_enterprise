defmodule AshEnterprise.Forecast.RunnerTest do
  @moduledoc """
  F1's pass bar (ADR 0098): a replay over frozen cutoffs produces one pinned
  run per cutoff with a typed answer (a result or an abstention with its
  reason), reviews attach only after the window closes and never rewrite a
  run, the same cutoff over the same data reproduces the same digest, and
  nothing here decides anything.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Bpmn.{Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{Backtest, ForecastReview, ForecastRun, ForecastSpec, Runner}

  @subject_type "AshEnterprise.Credentialing.Credential"
  @cutoff ~U[2026-01-10 00:00:00.000000Z]

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  test "the snapshot is as-known-at: open subjects, and the history of their age", %{
    tenant: tenant
  } do
    # Both still open at six days, as the open case is now.
    success = instance!(tenant)
    event!(tenant, success, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
    event!(tenant, success, :instance_completed, ~U[2025-12-09 00:00:00.000000Z])

    failure = instance!(tenant)
    event!(tenant, failure, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
    event!(tenant, failure, :instance_failed, ~U[2025-12-10 00:00:00.000000Z])

    # Finished on its second day: it never was an open six-day-old case.
    quick = instance!(tenant)
    event!(tenant, quick, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
    event!(tenant, quick, :instance_completed, ~U[2025-12-03 00:00:00.000000Z])

    # Was open at six days and has completed, but that window closes on 01-12.
    recent = instance!(tenant)
    event!(tenant, recent, :instance_started, ~U[2025-12-30 00:00:00.000000Z])
    event!(tenant, recent, :instance_completed, ~U[2026-01-06 00:00:00.000000Z])

    # Open at the cutoff.
    open = instance!(tenant)
    event!(tenant, open, :instance_started, ~U[2026-01-04 00:00:00.000000Z])

    # Started after the cutoff: not part of the question at all.
    later = instance!(tenant)
    event!(tenant, later, :instance_started, ~U[2026-01-11 00:00:00.000000Z])

    spec = spec!(tenant, %{minimum_cases: 2})
    run = Runner.issue(spec, @cutoff, tenant: tenant)

    assert run.population == %{"open" => 1, "answered" => 1, "horizon_days" => 7}
    assert run.result["probability"] == 0.5
    assert run.result["sample_size"] == 2

    assert [subject] = run.result["per_subject"]
    assert subject["instance_id"] == open.id
    assert subject["age_days"] == 6.0
    assert subject["probability"] == 0.5
    assert subject["sample_size"] == 2
    assert %{"completed" => 1, "failed" => 1, "still_open" => 0} = subject["outcomes"]

    # A range is earned (Claim), so an issued run states none.
    refute Map.has_key?(run.result, "interval")
    assert run.abstention == nil
    assert run.model == "recent_history_baseline"
    assert run.as_known_at == @cutoff
  end

  test "a case stuck for weeks is not given a new case's odds", %{tenant: tenant} do
    definition = definition!(tenant)

    case! = fn started, kind, ended ->
      instance = instance!(tenant, definition)
      event!(tenant, instance, :instance_started, started)
      if kind, do: event!(tenant, instance, kind, ended)
      instance
    end

    start = ~U[2025-11-01 00:00:00.000000Z]
    # Ten finish in three days. Of the four that last twenty, one ever completes.
    for _ <- 1..10, do: case!.(start, :instance_completed, DateTime.add(start, 3, :day))
    case!.(start, :instance_completed, DateTime.add(start, 24, :day))
    for _ <- 1..3, do: case!.(start, :instance_cancelled, DateTime.add(start, 40, :day))

    new = case!.(DateTime.add(@cutoff, -1, :day), nil, nil)
    stuck = case!.(DateTime.add(@cutoff, -20, :day), nil, nil)

    run = Runner.issue(spec!(tenant, %{minimum_cases: 4}), @cutoff, tenant: tenant)
    by_id = Map.new(run.result["per_subject"], &{&1["instance_id"], &1})

    # The stuck case has itself outlived one day, so it counts against the new one.
    assert by_id[new.id]["probability"] == 10 / 15
    assert by_id[stuck.id]["probability"] == 1 / 4
    assert_in_delta run.result["probability"], (10 / 15 + 1 / 4) / 2, 1.0e-9
    assert run.result["sample_size"] == 4

    # A score rests on its thinnest probability, and its range is the mean of the
    # two. A subject nobody could observe is in none of it.
    answered = Runner.answered(run)
    score = Backtest.score(answered, %{new.id => "still_open", stuck.id => "completed"})
    {low, _high} = Runner.wilson_interval(10, 15)
    {stuck_low, _high} = Runner.wilson_interval(1, 4)
    assert %{observed_count: 2, observed_rate: 0.5, cases: 4} = score
    assert_in_delta score.interval["low"], (low + stuck_low) / 2, 1.0e-9

    assert %{observed_count: 1, observed_rate: +0.0, cases: 15} =
             Backtest.score(answered, %{new.id => "still_open", stuck.id => "not_observed"})

    # Asking for more cases than ever got that old, the stuck one has no answer.
    # It says so, the new one keeps its own, and the review still follows both.
    cautious = spec!(tenant, %{key: "cautious", minimum_cases: 5})
    run = Runner.issue(cautious, @cutoff, tenant: tenant)
    by_id = Map.new(run.result["per_subject"], &{&1["instance_id"], &1})

    assert by_id[stuck.id]["abstention"] == "insufficient_history"
    refute Map.has_key?(by_id[stuck.id], "probability")
    assert run.result["probability"] == 10 / 15
    assert %{"open" => 2, "answered" => 1} = run.population

    event!(tenant, stuck, :instance_completed, DateTime.add(@cutoff, 1, :day))
    {:ok, review} = Runner.review(run, tenant: tenant, observed_at: Runner.window_end(run))
    assert review.outcomes["completed"] == [stuck.id]
    assert review.outcomes["still_open"] == [new.id]

    # Only the answered one is scored: its case did not complete.
    metrics = Backtest.metrics(run, review)
    assert %{observed_count: 1, unanswered: 1, observed_rate: +0.0} = metrics
    assert_in_delta metrics.brier, :math.pow(10 / 15, 2), 1.0e-9
  end

  test "an empty or thin history is a typed abstention, never a zero", %{tenant: tenant} do
    spec = spec!(tenant, %{minimum_cases: 5})
    run = Runner.issue(spec, @cutoff, tenant: tenant)

    assert run.abstention == :feature_unavailable
    assert run.result == nil
    assert run.abstention_reason =~ "no open subjects"

    open = instance!(tenant)
    event!(tenant, open, :instance_started, ~U[2026-01-04 00:00:00.000000Z])

    thin = Runner.issue(spec, @cutoff, tenant: tenant)
    assert thin.abstention == :insufficient_history
    assert thin.abstention_reason =~ "requires 5"
    assert thin.result == nil
  end

  test "the same cutoff over the same data reproduces the same digest", %{tenant: tenant} do
    open = instance!(tenant)
    event!(tenant, open, :instance_started, ~U[2026-01-04 00:00:00.000000Z])

    history = instance!(tenant)
    event!(tenant, history, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
    event!(tenant, history, :instance_completed, ~U[2025-12-09 00:00:00.000000Z])

    spec = spec!(tenant, %{minimum_cases: 1})

    first = Runner.issue(spec, @cutoff, tenant: tenant)
    second = Runner.issue(spec, @cutoff, tenant: tenant)

    assert first.run_digest == second.run_digest
    assert first.subject_scope_digest == second.subject_scope_digest
    refute first.id == second.id

    later = Runner.issue(spec, DateTime.add(@cutoff, 1, :second), tenant: tenant)
    refute later.run_digest == first.run_digest
  end

  test "a review attaches only after the window closes, and partitions outcomes", %{
    tenant: tenant
  } do
    [completed, errored, failed, cancelled, still_open] =
      for _ <- 1..5 do
        instance = instance!(tenant)
        event!(tenant, instance, :instance_started, ~U[2026-01-04 00:00:00.000000Z])
        instance
      end

    history = instance!(tenant)
    event!(tenant, history, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
    event!(tenant, history, :instance_completed, ~U[2025-12-09 00:00:00.000000Z])

    spec = spec!(tenant, %{minimum_cases: 1})
    run = Runner.issue(spec, @cutoff, tenant: tenant)

    assert {:error, :window_not_closed} =
             Runner.review(run, tenant: tenant, observed_at: ~U[2026-01-14 00:00:00.000000Z])

    event!(tenant, completed, :instance_completed, ~U[2026-01-12 00:00:00.000000Z])
    event!(tenant, errored, :instance_errored, ~U[2026-01-11 00:00:00.000000Z])
    event!(tenant, failed, :instance_failed, ~U[2026-01-11 00:00:00.000000Z])
    event!(tenant, cancelled, :instance_cancelled, ~U[2026-01-11 00:00:00.000000Z])
    event!(tenant, still_open, :instance_completed, ~U[2026-01-17 00:00:01.000000Z])

    {:ok, review} =
      Runner.review(run, tenant: tenant, observed_at: ~U[2026-01-18 00:00:00.000000Z])

    assert review.run_id == run.id
    assert review.window_end == ~U[2026-01-17 00:00:00.000000Z]

    assert review.outcomes == %{
             "completed" => [completed.id],
             "errored" => [errored.id],
             "failed" => [failed.id],
             "cancelled" => [cancelled.id],
             "still_open" => [still_open.id],
             "not_observed" => []
           }

    assert review.counts["completed"] == 1
    assert review.counts["not_observed"] == 0
  end

  test "the roll-forward replay reports the baseline and keeps abstentions visible", %{
    tenant: tenant
  } do
    # Four cases that were still open at six days. One completes in the week
    # after that; of the two still open at sixteen days, one completes then.
    for {kind, ended} <- [
          {:instance_completed, ~U[2025-12-09 00:00:00.000000Z]},
          {:instance_failed, ~U[2025-12-10 00:00:00.000000Z]},
          {:instance_completed, ~U[2025-12-21 00:00:00.000000Z]},
          {:instance_cancelled, ~U[2025-12-31 00:00:00.000000Z]}
        ] do
      past = instance!(tenant)
      event!(tenant, past, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
      event!(tenant, past, kind, ended)
    end

    # Two open cases at the first cutoff: one resolves, one does not.
    # Open at the first cutoff, and resolves inside the seven-day window.
    a = instance!(tenant)
    event!(tenant, a, :instance_started, ~U[2026-01-04 00:00:00.000000Z])
    event!(tenant, a, :instance_completed, ~U[2026-01-10 12:00:00.000000Z])

    b = instance!(tenant)
    event!(tenant, b, :instance_started, ~U[2026-01-04 00:00:00.000000Z])

    spec = spec!(tenant, %{minimum_cases: 2})

    assert {:ok, report} =
             Backtest.replay(spec, [@cutoff, ~U[2026-01-20 00:00:00.000000Z]], tenant: tenant)

    assert report.cutoffs == 2
    assert length(report.rows) == 2
    assert Enum.all?(report.rows, &match?(%ForecastRun{}, &1.run))
    assert Enum.all?(report.rows, &match?(%ForecastReview{}, &1.review))

    first = hd(report.rows)
    assert first.metrics.abstained? == false
    assert first.metrics.probability == 0.25
    assert_in_delta first.metrics.brier, (0.75 ** 2 + 0.25 ** 2) / 2, 1.0e-9
    assert first.metrics.observed_rate == 0.5

    # At the second cutoff only b is open, and it is sixteen days old: its odds
    # are those of the two past cases that lasted as long.
    second = Enum.at(report.rows, 1)
    assert second.metrics.probability == 0.5
    assert second.metrics.cases == 2

    assert is_number(report.summary.mean_brier)
    assert report.summary.abstention_rate == 0.0
    # Row one's observed rate sits inside the stated interval; row two's
    # does not. Coverage is the fraction that does, never a badge.
    assert report.summary.coverage == 0.5
    assert report.summary.answered == 2

    # Two cutoffs over a handful of cases are still not enough evidence.
    assert %{met?: false, cutoffs: 0} = report.summary.evidence
  end

  describe "enough evidence" do
    test "a replay in which every run abstains does not meet the bar", %{tenant: tenant} do
      cutoffs = for week <- 0..5, do: DateTime.add(@cutoff, week * 7, :day)

      assert {:ok, report} = Backtest.replay(spec!(tenant, %{}), cutoffs, tenant: tenant)

      assert report.summary.abstention_rate == 1.0
      assert %{met?: false, cutoffs: 0} = report.summary.evidence
    end

    test "it takes four scored cutoffs a horizon apart, over twenty cases", %{tenant: tenant} do
      definition = definition!(tenant)

      for index <- 1..20 do
        settled = instance!(tenant, definition)
        # Older than the open case gets in any of these replays.
        event!(tenant, settled, :instance_started, ~U[2025-11-01 00:00:00.000000Z])
        kind = if rem(index, 2) == 0, do: :instance_completed, else: :instance_errored
        event!(tenant, settled, kind, ~U[2025-12-11 00:00:00.000000Z])
      end

      open = instance!(tenant, definition)
      event!(tenant, open, :instance_started, ~U[2026-01-04 00:00:00.000000Z])

      evidence = fn days ->
        cutoffs = Enum.map(days, &DateTime.add(@cutoff, &1, :day))
        spec = spec!(tenant, %{key: "evidence_#{System.unique_integer([:positive])}"})
        {:ok, report} = Backtest.replay(spec, cutoffs, tenant: tenant)
        assert report.summary.answered == length(days)
        report.summary.evidence
      end

      assert %{met?: true, cutoffs: 4} = evidence.([0, 7, 14, 21])
      assert %{met?: false, cutoffs: 3} = evidence.([0, 7, 14])
      # Eight daily cutoffs are two windows seen again and again.
      assert %{met?: false, cutoffs: 2} = evidence.(Enum.to_list(0..7))
    end
  end

  test "a run stores a result or a typed abstention, exactly one" do
    base = %{
      spec_id: Ash.UUID.generate(),
      spec_key: "k",
      as_known_at: @cutoff,
      horizon_days: 7,
      runner_version: "test",
      subject_scope_digest: "sha256:x",
      run_digest: "sha256:y"
    }

    assert {:error, %Ash.Error.Invalid{}} =
             ForecastRun
             |> Ash.Changeset.for_create(:issue, base)
             |> Ash.create(tenant: Ash.UUID.generate(), authorize?: false)
  end

  test "runs and reviews have no way to rewrite themselves" do
    for resource <- [ForecastRun, ForecastReview] do
      types = resource |> Ash.Resource.Info.actions() |> Enum.map(& &1.type) |> Enum.uniq()
      refute :update in types
      refute :destroy in types
      assert :create in types
      assert :read in types
    end
  end

  # --- fixtures -------------------------------------------------------------

  defp spec!(tenant, attrs) do
    ForecastSpec
    |> Ash.Changeset.for_create(
      :declare,
      Map.merge(
        %{
          key: "credentialing.open_case.success_7d",
          question: "Will an open case reach terminal success within 7 days?",
          subject_type: @subject_type,
          horizon_days: 7,
          minimum_cases: 2
        },
        attrs
      )
    )
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp instance!(tenant), do: instance!(tenant, definition!(tenant))

  defp instance!(tenant, definition) do
    Instance
    |> Ash.Changeset.for_create(:create, %{
      subject_type: @subject_type,
      subject_id: Ash.UUID.generate(),
      execution_context: :live,
      definition_id: definition.id
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp definition!(tenant) do
    AshEnterprise.Bpmn.Definition
    |> Ash.Changeset.for_create(:create, %{
      key: "forecast_test_#{System.unique_integer([:positive])}",
      name: "Forecast test process",
      xml:
        ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
          ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:forecast-test">) <>
          ~S(<process id="forecast_test" isExecutable="true">) <>
          ~S(<startEvent id="start"/><endEvent id="end"/>) <>
          ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
          ~S(</process></definitions>)
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp event!(tenant, instance, kind, at) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind})
    |> Ash.Changeset.force_change_attribute(:recorded_at, at)
    |> Ash.create!(tenant: tenant, authorize?: false)
  end
end
