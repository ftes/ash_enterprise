defmodule AshEnterprise.Forecast.CasesTest do
  @moduledoc """
  What a forecast counts (plan §5 F1): live work only, a superseded instance as
  one case with its replacement, and a designed "no" apart from the engine giving up.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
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
    %{tenant: admin.tenant, definition: definition!(admin.tenant)}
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
    assert Cases.outcome(case_item, 7, @cutoff) == :still_open
    assert Cases.outcome(case_item, 10, @cutoff) == :completed
  end

  test "the engine's own restart is read as one case", context do
    engine = [actor: SystemActor.process(), tenant: context.tenant]
    Definition.publish!(context.definition, engine)

    old =
      AshBpmn.start_instance!(
        AshEnterprise.Bpmn,
        [
          definition_id: context.definition.id,
          subject_type: @subject_type,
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
    assert Cases.outcome(case_item, 7, @cutoff) == :unknown

    snapshot = Runner.snapshot([case_item], @cutoff, 7)
    assert %{open: [], cases: 0, successes: 0, unknown: 1} = snapshot
    assert Induce.corpus(context.tenant, @subject_type, @cutoff) == []
  end

  test "a designed no settles at once; the engine giving up waits for the window", context do
    errored = started!(context, ~D[2026-01-08])
    event!(context, errored, :instance_errored, ~D[2026-01-09])
    failed = started!(context, ~D[2026-01-08])
    event!(context, failed, :instance_failed, ~D[2026-01-09])
    event!(context, failed, :instance_completed, ~D[2026-01-12])

    by_id = Map.new(known(context), &{&1.id, &1})
    assert Cases.outcome(by_id[errored.id], 7, @cutoff) == :errored
    assert Cases.outcome(by_id[failed.id], 7, @cutoff) == :pending

    # Retried and finished inside its window, it is a success once that is known.
    later = at(~D[2026-01-16])
    retried = @subject_type |> Cases.known_at(context.tenant, later) |> find(failed.id)
    assert Cases.outcome(retried, 7, later) == :completed
  end

  test "a review follows a subject into the instance that replaced it", context do
    settled = started!(context, ~D[2025-12-01])
    event!(context, settled, :instance_completed, ~D[2025-12-02])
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
  defp find(cases, id), do: Enum.find(cases, &(&1.id == id))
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

  defp event!(context, instance, kind, date) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind})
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
