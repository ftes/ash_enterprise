defmodule AshEnterprise.Forecast.CompareTest do
  @moduledoc """
  F3's pass bar (ADR 0098, plan §5): the report states Brier, log loss,
  interval width, coverage and abstentions per contender on a frozen split,
  the baseline is always present, and a percentage label exists only when a
  coverage claim was earned.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{Claim, Compare}

  @subject_type "AshEnterprise.Credentialing.Credential"
  @cutoff ~U[2026-01-10 00:00:00.000000Z]
  @split_at ~U[2025-12-15 00:00:00.000000Z]

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant, definition: definition!(admin.tenant)}
  end

  test "the table names every contender with its metrics and the baseline", %{
    tenant: tenant,
    definition: definition
  } do
    for {{depth, outcome}, index} <- Enum.with_index(discovery_plan()),
        do: seed_case!(tenant, definition, Date.add(~D[2025-12-01], index), depth, outcome)

    for {{depth, outcome}, index} <- Enum.with_index(holdout_plan()),
        do: seed_case!(tenant, definition, Date.add(~D[2025-12-20], index), depth, outcome)

    assert {:ok, table} =
             Compare.table(tenant, @subject_type,
               cutoff: @cutoff,
               split_at: @split_at,
               minimum_cases: 10
             )

    assert table.baseline == "recent_history"
    assert table.discovery == 12
    assert table.held_out == 10

    by_name = Map.new(table.contenders, &{&1.contender, &1})

    assert Map.keys(by_name) |> Enum.sort() == [
             "baseline",
             "challenger",
             "induced",
             "persistence"
           ]

    for name <- ["baseline", "induced", "challenger"] do
      row = Map.fetch!(by_name, name)
      assert row.cases == 10
      assert is_number(row.brier)
      assert is_number(row.log_loss)
      assert is_number(row.coverage)
      assert is_number(row.width)
      assert row.abstentions == 0
    end

    # The planted guard buys something the baseline does not.
    assert by_name["induced"].brier < by_name["baseline"].brier

    # With one definition in the corpus the challenger has no dimension to
    # stratify on, so it is the baseline — reported, not hidden.
    assert_in_delta by_name["challenger"].brier, by_name["baseline"].brier, 1.0e-9
  end

  describe "a percentage is earned" do
    test "below the minimum sample it is refused, and no label exists" do
      assessment = Claim.assess(List.duplicate(true, 10))

      assert assessment.earned? == false
      assert assessment.reason == :n_below_minimum
      assert assessment.observed_coverage == nil
      assert Claim.label(assessment) == nil
    end

    test "coverage materially below nominal is refused" do
      assessment = Claim.assess(List.duplicate(true, 14) ++ List.duplicate(false, 6))

      assert assessment.earned? == false
      assert assessment.reason == :coverage_below_nominal
      assert assessment.observed_coverage == 0.7
      assert Claim.label(assessment) == nil
    end

    test "coverage at nominal earns the label" do
      assessment = Claim.assess(List.duplicate(true, 19) ++ [false])

      assert assessment.earned? == true
      assert assessment.reason == nil
      assert assessment.observed_coverage == 0.95
      assert Claim.label(assessment) == "95%"
    end
  end

  test "persistence is named, and a run of equal outcomes is what it predicts", %{
    tenant: tenant,
    definition: definition
  } do
    # Runs of four, spaced eight days apart, so every prior case's own
    # seven-day window had closed by its successor's start.
    outcomes =
      [1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0] ++ [0, 0, 0]

    start = ~D[2026-08-01]

    for {label, index} <- Enum.with_index(outcomes),
        do:
          seed_case!(
            tenant,
            definition,
            Date.add(start, index * 8),
            0,
            if(label == 1, do: :success, else: :failure)
          )

    assert {:ok, table} =
             Compare.table(tenant, @subject_type,
               cutoff: ~U[2027-01-10 00:00:00.000000Z],
               split_at: ~U[2026-11-25 00:00:00.000000Z],
               horizon_days: 7,
               minimum_cases: 10
             )

    by_name = Map.new(table.contenders, &{&1.contender, &1})
    persistence = Map.fetch!(by_name, "persistence")
    baseline = Map.fetch!(by_name, "baseline")

    assert persistence.cases == 3
    assert persistence.abstentions == 0
    # The last run in discovery is zeros, so every held-out zero was the
    # previous observation too.
    assert persistence.brier == 0.0
    assert baseline.brier > 0.2
    assert persistence.brier < baseline.brier
  end

  test "persistence abstains when no prior case could have been known", %{tenant: tenant} do
    known = definition!(tenant)
    fresh = definition!(tenant)

    # The known definition carries the history the other models train on.
    for {label, index} <- Enum.with_index([1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0]),
        do:
          seed_case!(
            tenant,
            known,
            Date.add(~D[2026-08-01], index * 8),
            0,
            if(label == 1, do: :success, else: :failure)
          )

    # The fresh definition's first cases are all held-out: no prior exists.
    for index <- 0..1,
        do:
          seed_case!(
            tenant,
            fresh,
            Date.add(~D[2026-12-03], index * 8),
            0,
            :success
          )

    assert {:ok, table} =
             Compare.table(tenant, @subject_type,
               cutoff: ~U[2027-01-10 00:00:00.000000Z],
               split_at: ~U[2026-11-25 00:00:00.000000Z],
               horizon_days: 7,
               minimum_cases: 10
             )

    by_name = Map.new(table.contenders, &{&1.contender, &1})
    persistence = Map.fetch!(by_name, "persistence")
    baseline = Map.fetch!(by_name, "baseline")

    assert persistence.cases == 2
    # The fresh definition's first case has no prior at all; its second case's
    # predecessor closed in time, so exactly one abstention.
    assert persistence.abstentions == 1

    # The abstained case does not enter the average: the one answered case is
    # the fresh definition's second, whose prior was a :success -> exact.
    assert persistence.brier == 0.0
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
      key: "forecast_f3_#{System.unique_integer([:positive])}",
      name: "Forecast compare test",
      xml:
        ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
          ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:forecast-f3">) <>
          ~S(<process id="forecast_f3" isExecutable="true">) <>
          ~S(<startEvent id="start"/><endEvent id="end"/>) <>
          ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
          ~S(</process></definitions>)
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end
end
