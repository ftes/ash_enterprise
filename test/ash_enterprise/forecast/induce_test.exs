defmodule AshEnterprise.Forecast.InduceTest do
  @moduledoc """
  F2's pass bar (ADR 0098, plan §5): on a synthetic log with a planted guard,
  the search recovers the guard, its held-out Brier beats the baseline's, and
  the baseline is still reported. The vocabulary cannot name a value nobody
  recorded, and the search refuses a corpus too thin to split.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{Induce, RuleProposer}

  @subject_type "AshEnterprise.Credentialing.Credential"
  @cutoff ~U[2026-01-10 00:00:00.000000Z]
  @split_at ~U[2025-12-15 00:00:00.000000Z]

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant, definition: definition!(admin.tenant)}
  end

  test "recovers the planted guard and beats the baseline on the held-out split", %{
    tenant: tenant,
    definition: definition
  } do
    # Discovery (12 cases before the split): depth 0 resolves 5 of 6, depth 3
    # resolves 1 of 6. Held out (10 cases after it): the same relation,
    # weaker.
    for {{depth, outcome}, index} <- Enum.with_index(discovery_plan()),
        do: seed_case!(tenant, definition, Date.add(~D[2025-12-01], index), depth, outcome)

    for {{depth, outcome}, index} <- Enum.with_index(holdout_plan()),
        do: seed_case!(tenant, definition, Date.add(~D[2025-12-20], index), depth, outcome)

    assert {:ok, report} =
             Induce.search(tenant, @subject_type,
               cutoff: @cutoff,
               split_at: @split_at,
               minimum_cases: 10
             )

    # The planted guard is the only feature that separates: one trigger_depth
    # value. Either side of the split is an equally good explanation.
    assert [{:has, :trigger_depth, value}] = report.guard
    assert value in [0, 3]

    assert report.baseline == "recent_history"
    assert is_number(report.discovery.brier_baseline)
    assert is_number(report.discovery.brier_induced)
    assert report.discovery.cases == 12
    assert report.held_out.cases == 10
    assert is_number(report.held_out.brier_baseline)
    assert is_number(report.held_out.brier_induced)
    assert report.held_out.improves?
    assert report.held_out.brier_induced < report.held_out.brier_baseline
  end

  test "the same seed reproduces the same guard and the same numbers", %{
    tenant: tenant,
    definition: definition
  } do
    for {{depth, outcome}, index} <- Enum.with_index(discovery_plan()),
        do: seed_case!(tenant, definition, Date.add(~D[2025-12-01], index), depth, outcome)

    for {{depth, outcome}, index} <- Enum.with_index(holdout_plan()),
        do: seed_case!(tenant, definition, Date.add(~D[2025-12-20], index), depth, outcome)

    {:ok, first} = Induce.search(tenant, @subject_type, cutoff: @cutoff, split_at: @split_at)
    {:ok, second} = Induce.search(tenant, @subject_type, cutoff: @cutoff, split_at: @split_at)

    assert first.guard == second.guard
    assert first.held_out == second.held_out
    assert first.discovery.brier_induced == second.discovery.brier_induced
  end

  test "a corpus too thin to split is refused, not guessed", %{tenant: tenant} do
    assert {:error, {:insufficient_discovery, 0}} =
             Induce.search(tenant, @subject_type,
               cutoff: @cutoff,
               split_at: @split_at,
               minimum_cases: 10
             )
  end

  test "the vocabulary cannot name a value nobody recorded" do
    case_item = %{
      subject_id: Ash.UUID.generate(),
      started_at: ~U[2025-12-01 00:00:00.000000Z],
      outcome: :success,
      triples: [{Ash.UUID.generate(), :trigger_depth, 0}]
    }

    guards = RuleProposer.guards([case_item], %{features: Induce.features()})

    refute Enum.any?(guards, fn guard ->
             Enum.any?(guard, &match?({:has, :trigger_depth, 9}, &1))
           end)

    assert Enum.any?(guards, fn guard ->
             Enum.any?(guard, &match?({:has, :trigger_depth, 0}, &1))
           end)
  end

  # --- fixtures -------------------------------------------------------------

  defp discovery_plan do
    List.duplicate({0, :success}, 5) ++
      [{0, :failure}] ++ [{3, :success}] ++ List.duplicate({3, :failure}, 5)
  end

  defp holdout_plan do
    List.duplicate({0, :success}, 4) ++
      [{0, :failure}] ++ [{3, :success}] ++ List.duplicate({3, :failure}, 4)
  end

  defp seed_case!(tenant, definition, date, depth, outcome) do
    start = DateTime.new!(date, ~T[00:00:00.000000], "Etc/UTC")

    instance =
      Instance
      |> Ash.Changeset.for_create(:create, %{
        subject_type: @subject_type,
        subject_id: Ash.UUID.generate(),
        execution_context: :live,
        definition_id: definition.id,
        trigger_depth: depth
      })
      |> Ash.create!(tenant: tenant, authorize?: false)

    event!(tenant, instance, :instance_started, start)

    event!(tenant, instance, terminal_kind(outcome), DateTime.add(start, 86_400, :second))
  end

  defp terminal_kind(:success), do: :instance_completed
  defp terminal_kind(:failure), do: :instance_failed

  defp event!(tenant, instance, kind, at) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind})
    |> Ash.Changeset.force_change_attribute(:recorded_at, at)
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp definition!(tenant) do
    Definition
    |> Ash.Changeset.for_create(:create, %{
      key: "forecast_f2_#{System.unique_integer([:positive])}",
      name: "Forecast induction test",
      xml:
        ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
          ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:forecast-f2">) <>
          ~S(<process id="forecast_f2" isExecutable="true">) <>
          ~S(<startEvent id="start"/><endEvent id="end"/>) <>
          ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
          ~S(</process></definitions>)
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end
end
