defmodule AshEnterprise.Forecast.CasesTest do
  @moduledoc """
  What a forecast counts (plan §5 F1): live work only, a superseded instance as
  one case with its replacement, and a designed "no" apart from the engine giving up.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, HumanTask, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{Cases, ForecastSpec, Induce, Runner}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Repo

  @subject_type "AshEnterprise.Credentialing.Credential"
  @cutoff ~U[2026-01-10 00:00:00.000000Z]

  # One step a person decides, so a run started through the engine waits.
  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                     xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                     id="Definitions_cases" targetNamespace="urn:forecast-cases">
    <bpmn2:process id="Process_cases" isExecutable="true">
      <bpmn2:startEvent id="Start"><bpmn2:outgoing>Flow_1</bpmn2:outgoing></bpmn2:startEvent>
      <bpmn2:userTask id="Review" name="Review the case">
        <bpmn2:extensionElements>
          <ash:taskConfig>
            <ash:candidates><ash:candidate kind="role" of="Administrator"/></ash:candidates>
            <ash:outcomes><ash:outcome name="confirmed"/></ash:outcomes>
          </ash:taskConfig>
        </bpmn2:extensionElements>
        <bpmn2:incoming>Flow_1</bpmn2:incoming>
        <bpmn2:outgoing>Flow_2</bpmn2:outgoing>
      </bpmn2:userTask>
      <bpmn2:endEvent id="End"><bpmn2:incoming>Flow_2</bpmn2:incoming></bpmn2:endEvent>
      <bpmn2:sequenceFlow id="Flow_1" sourceRef="Start" targetRef="Review"/>
      <bpmn2:sequenceFlow id="Flow_2" sourceRef="Review" targetRef="End"/>
    </bpmn2:process>
  </bpmn2:definitions>
  """

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{tenant: admin.tenant, user: admin.user, definition: definition!(admin.tenant)}
  end

  test "only live instances count, and a missing context is not live", context do
    live = started!(context, ~D[2025-12-01])

    for other <- [:scenario, :eval, :shadow, nil] do
      instance = started!(context, ~D[2025-12-01], other)
      event!(context, instance, :instance_completed, ~D[2025-12-02])
    end

    assert [%{id: id}] = known(context)
    assert id == live.id

    # The induction corpus answers from the same cases.
    assert [%{outcome: :failure}] = Induce.corpus(context.tenant, @subject_type, @cutoff)
  end

  test "a superseded instance and its replacement are one case from the first start", context do
    old = started!(context, ~D[2025-12-01])
    new = started!(context, ~D[2025-12-06])
    supersede!(context, old, new, ~D[2025-12-06])
    event!(context, new, :instance_completed, ~D[2025-12-10])

    assert [case_item] = known(context)
    assert case_item.id == new.id
    assert case_item.first.id == old.id
    assert case_item.instance_ids == Enum.sort([old.id, new.id])
    assert Cases.standing(case_item, at(~D[2025-12-11])) == :completed

    # Nine days from the first start, four from the second: not within seven.
    assert Cases.outcome(case_item, case_item.started_at, 7, @cutoff) == :still_open
    assert Cases.outcome(case_item, case_item.started_at, 10, @cutoff) == :completed
  end

  test "the engine's own restart is read as one case", context do
    engine = [actor: SystemActor.process(), tenant: context.tenant]
    Definition.publish!(context.definition, engine)

    old =
      AshBpmn.start_instance!(
        AshEnterprise.Bpmn,
        [
          definition_id: context.definition.id,
          subject_type: "Elixir." <> @subject_type,
          subject_id: Ash.UUID.generate(),
          execution_context: :live
        ] ++ engine
      )

    {:ok, %{successor: new}} = AshBpmn.restart_instance(old, engine)

    now = DateTime.utc_now()
    assert [case_item] = Cases.known_at(@subject_type, context.tenant, now)
    assert case_item.id == new.id
    assert case_item.first.id == old.id
    assert Cases.standing(case_item, now) == :still_open
  end

  test "a task a person decides is a finished step, as the engine records it", context do
    engine = [actor: SystemActor.process(), tenant: context.tenant]
    Definition.publish!(context.definition, engine)

    instance =
      AshBpmn.start_instance!(
        AshEnterprise.Bpmn,
        [
          definition_id: context.definition.id,
          subject_type: "Elixir." <> @subject_type,
          subject_id: Ash.UUID.generate(),
          execution_context: :live
        ] ++ engine
      )

    # Waiting at the task is not having finished it.
    now = DateTime.utc_now()
    assert [waiting] = Cases.known_at(@subject_type, context.tenant, now)
    assert Cases.last_step(waiting, now) == nil

    [task] =
      HumanTask
      |> Ash.Query.filter(instance_id == ^instance.id)
      |> Ash.read!(tenant: context.tenant, authorize?: false)

    AshBpmn.complete_task!(task, outcome: "confirmed", actor: context.user)

    assert [decided] = Cases.known_at(@subject_type, context.tenant, DateTime.utc_now())
    assert {_at, {definition_id, "Review"}} = hd(decided.steps)
    assert definition_id == context.definition.id
    assert Cases.last_step(decided, now) == nil
  end

  test "a case keeps its steps through a restart, and knows none from after the cutoff",
       context do
    old = started!(context, ~D[2025-12-01])
    event!(context, old, :node_completed, ~D[2025-12-02], "Check")
    event!(context, old, :timer_fired, ~D[2025-12-03], "Remind")
    new = started!(context, ~D[2025-12-06])
    supersede!(context, old, new, ~D[2025-12-06])
    event!(context, new, :child_completed, ~D[2025-12-08], "Verify")
    event!(context, new, :task_completed, ~D[2026-01-11], "Sign")

    assert [case_item] = known(context)
    step = fn date -> Cases.last_step(case_item, at(date)) end

    assert step.(~D[2025-12-01]) == nil
    assert step.(~D[2025-12-07]) == {context.definition.id, "Check"}
    assert step.(~D[2026-01-20]) == {context.definition.id, "Verify"}
  end

  test "a supersede recorded after the cutoff is not known at it", context do
    old = started!(context, ~D[2026-01-08])
    new = started!(context, ~D[2026-01-12])
    supersede!(context, old, new, ~D[2026-01-12])

    assert [%{id: id, instance_ids: [id]} = case_item] = known(context)
    assert id == old.id
    assert Cases.standing(case_item, @cutoff) == :still_open
  end

  test "a replacement nobody can read leaves the case unknown, not failed", context do
    old = started!(context, ~D[2025-12-01])
    new = started!(context, ~D[2025-12-03])
    supersede!(context, old, new, ~D[2025-12-03])
    forget!(new)

    assert [case_item] = known(context)
    assert Cases.outcome(case_item, case_item.started_at, 7, @cutoff) == :unknown
    assert Runner.snapshot([case_item], @cutoff, 7) == []
    assert Induce.corpus(context.tenant, @subject_type, @cutoff) == []

    # It was still readable at one day old, so it is in an open case's history as
    # an unknown, and in no count.
    open = started!(context, ~D[2026-01-09])
    assert [subject] = Runner.snapshot(known(context), @cutoff, 7)
    assert %{cases: 0, unknown: 1} = subject
    assert subject.id == open.id
  end

  test "nothing settles before its window closes, however early it ended", context do
    quick = started!(context, ~D[2026-01-04])
    event!(context, quick, :instance_completed, ~D[2026-01-05])
    failed = started!(context, ~D[2026-01-04])
    event!(context, failed, :instance_failed, ~D[2026-01-05])
    event!(context, failed, :instance_completed, ~D[2026-01-08])

    outcomes = fn known_at ->
      for c <- Cases.known_at(@subject_type, context.tenant, known_at),
          into: %{},
          do: {c.id, Cases.outcome(c, c.started_at, 7, known_at)}
    end

    # Counted at once, the quick ending would reach the history a week before any
    # slow case that started the same day.
    assert outcomes.(@cutoff) == %{quick.id => :pending, failed.id => :pending}

    # Retried and finished inside its window, the failed one is a success.
    assert outcomes.(at(~D[2026-01-11])) == %{quick.id => :completed, failed.id => :completed}
  end

  test "a case is compared only with cases that were still open at its age", context do
    quick = started!(context, ~D[2025-12-01])
    event!(context, quick, :instance_completed, ~D[2025-12-03])
    slow = started!(context, ~D[2025-12-01])
    event!(context, slow, :instance_completed, ~D[2025-12-15])
    refused = started!(context, ~D[2025-12-01])
    event!(context, refused, :instance_errored, ~D[2025-12-20])
    stuck = started!(context, ~D[2025-12-20])

    at_age = fn days ->
      known(context)
      |> Cases.comparable(days * 86_400_000_000, 7, @cutoff)
      |> Map.new(fn {c, standing} -> {c.id, standing} end)
    end

    assert at_age.(0) == %{
             quick.id => :completed,
             slow.id => :still_open,
             refused.id => :still_open,
             stuck.id => :still_open
           }

    # Two days old is when the quick one ended, so it says nothing from there on.
    assert at_age.(2) == Map.delete(at_age.(0), quick.id)

    assert at_age.(10) == %{
             slow.id => :completed,
             refused.id => :still_open,
             stuck.id => :still_open
           }

    # The stuck case is 21 days old: its own window is still to come.
    assert at_age.(15) == %{refused.id => :errored}
    assert at_age.(21) == %{}
  end

  test "a review follows a subject into the instance that replaced it", context do
    settled = started!(context, ~D[2025-12-01])
    event!(context, settled, :instance_completed, ~D[2025-12-05])
    [moved, lost] = for _ <- 1..2, do: started!(context, ~D[2026-01-08])

    run = Runner.issue(spec!(context), @cutoff, tenant: context.tenant)
    assert run.population["open"] == 2

    new = started!(context, ~D[2026-01-11])
    supersede!(context, moved, new, ~D[2026-01-11])
    event!(context, new, :instance_completed, ~D[2026-01-13])

    gone = started!(context, ~D[2026-01-11])
    supersede!(context, lost, gone, ~D[2026-01-11])
    forget!(gone)

    {:ok, review} =
      Runner.review(run, tenant: context.tenant, observed_at: Runner.window_end(run))

    assert review.outcomes["completed"] == [moved.id]
    assert review.outcomes["not_observed"] == [lost.id]
  end

  # --- fixtures -------------------------------------------------------------

  defp known(context), do: Cases.known_at(@subject_type, context.tenant, @cutoff)
  defp at(date), do: DateTime.new!(date, ~T[00:00:00.000000], "Etc/UTC")

  defp started!(context, date, execution_context \\ :live) do
    instance =
      Instance
      |> Ash.Changeset.for_create(:create, %{
        subject_type: @subject_type,
        subject_id: Ash.UUID.generate(),
        execution_context: execution_context,
        definition_id: context.definition.id
      })
      |> Ash.create!(tenant: context.tenant, authorize?: false)

    event!(context, instance, :instance_started, date)
    instance
  end

  defp supersede!(context, old, new, date) do
    Instance.supersede!(old, new.id, tenant: context.tenant, authorize?: false)
    event!(context, old, :instance_superseded, date)
  end

  # No action deletes an instance, so the row goes the way a purge would take it.
  defp forget!(%{id: id}) do
    Repo.query!("DELETE FROM bpmn_process_events WHERE instance_id = $1", [Ecto.UUID.dump!(id)])
    Repo.query!("DELETE FROM bpmn_instances WHERE id = $1", [Ecto.UUID.dump!(id)])
  end

  defp event!(context, instance, kind, date, node_id \\ nil) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{
      instance_id: instance.id,
      kind: kind,
      node_id: node_id
    })
    |> Ash.Changeset.force_change_attribute(:recorded_at, at(date))
    |> Ash.create!(tenant: context.tenant, authorize?: false)
  end

  defp spec!(context) do
    ForecastSpec
    |> Ash.Changeset.for_create(:declare, %{
      key: "cases_test.success_7d",
      question: "Will an open case reach terminal success within 7 days?",
      subject_type: @subject_type,
      horizon_days: 7,
      minimum_cases: 1
    })
    |> Ash.create!(tenant: context.tenant, authorize?: false)
  end

  defp definition!(tenant) do
    Definition
    |> Ash.Changeset.for_create(:create, %{
      key: "forecast_cases_#{System.unique_integer([:positive])}",
      name: "Forecast cases test",
      xml: @xml
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end
end
