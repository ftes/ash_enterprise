defmodule AshEnterprise.Forecast.HistoryBacktestTest do
  @moduledoc """
  The rolling backtest scores a cutoff's prediction against what the open
  instances went on to do - never against what was known at the cutoff - and
  excludes an instance whose own window has not closed by the observation
  instant rather than counting it as a failure.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.HistoryBacktest

  @subject_type "AshEnterprise.Credentialing.Credential"

  setup do
    admin = tenant!()
    %{tenant: admin.tenant}
  end

  test "scores each cutoff against the outcomes the instances went on to have", %{tenant: tenant} do
    definition = definition!(tenant)

    # Settled history: one success, and one the process answered "no" to.
    seed!(tenant, definition, "2025-12-01", :instance_completed, "2025-12-02")
    seed!(tenant, definition, "2025-12-01", :instance_errored, "2025-12-02")
    # Open at 12-05 and completes inside its window.
    seed!(tenant, definition, "2025-12-03", :instance_completed, "2025-12-09")
    # Open at 12-12 and never completes.
    seed!(tenant, definition, "2025-12-08", :instance_failed, "2025-12-20")
    # Open at 12-15 and still undecided at the observation instant.
    seed!(tenant, definition, "2025-12-14", nil, nil)

    {:ok, report} =
      HistoryBacktest.rolling(tenant, @subject_type,
        cutoffs: [
          ~U[2025-12-05 00:00:00.000000Z],
          ~U[2025-12-12 00:00:00.000000Z],
          ~U[2025-12-15 00:00:00.000000Z]
        ],
        horizon_days: 7,
        minimum_cases: 2,
        holdout_days: 7,
        observed_at: ~U[2025-12-16 00:00:00.000000Z]
      )

    [first, second, third] = report.rows

    # At 12-05 the only open subject is the one that later completed: the
    # one known case is a success out of two, and the label is the success.
    assert first.open == 1
    assert first.excluded_pending == 0
    assert first.baseline.probability == 0.5
    assert_in_delta first.baseline.brier, 0.25, 1.0e-9

    # At 12-12 the open subject is the one that never completes: two successes
    # out of three closed-window cases, and the label is a failure.
    assert second.open == 1
    assert second.baseline.probability == 2 / 3
    assert_in_delta second.baseline.brier, :math.pow(2 / 3, 2), 1.0e-9

    # At 12-15 the subject started on 12-14 is still inside its window at the
    # observation instant, so it is excluded, not scored as a failure.
    assert third.open == 1
    assert third.excluded_pending == 1

    assert report.summary.cutoffs == 3
    assert report.summary.answered == 3
    assert report.summary.population == 3

    # Every cutoff answered, over two or three cases: not enough evidence.
    assert %{met?: false, cutoffs: 0} = report.summary.evidence

    # With no window given it walks the span the tenant actually recorded:
    # 12-01 (the earliest start) to 12-20 (the latest event), weekly.
    {:ok, walked} =
      HistoryBacktest.rolling(tenant, @subject_type,
        horizon_days: 7,
        minimum_cases: 2,
        observed_at: ~U[2025-12-16 00:00:00.000000Z]
      )

    assert walked.cutoffs == 3

    assert Enum.map(walked.rows, & &1.cutoff) == [
             ~U[2025-12-01 00:00:00.000000Z],
             ~U[2025-12-08 00:00:00.000000Z],
             ~U[2025-12-15 00:00:00.000000Z]
           ]
  end

  test "a subject that had not started by the observation instant is pending", %{tenant: tenant} do
    seed!(tenant, definition!(tenant), "2025-12-10", nil, nil)

    {:ok, %{rows: [row]}} =
      HistoryBacktest.rolling(tenant, @subject_type,
        cutoffs: [~U[2025-12-12 00:00:00.000000Z]],
        observed_at: ~U[2025-12-09 00:00:00.000000Z]
      )

    assert %{open: 0, excluded_pending: 1} = row
  end

  test "thin history abstains rather than guessing", %{tenant: tenant} do
    definition = definition!(tenant)
    seed!(tenant, definition, "2025-12-01", :instance_completed, "2025-12-02")
    seed!(tenant, definition, "2025-12-02", :instance_failed, "2025-12-03")
    # Open at the cutoff, so the abstention is about thin history, not an
    # empty population.
    seed!(tenant, definition, "2025-12-05", nil, nil)

    {:ok, report} =
      HistoryBacktest.rolling(tenant, @subject_type,
        cutoffs: [~U[2025-12-06 00:00:00.000000Z]],
        horizon_days: 7,
        minimum_cases: 10,
        observed_at: ~U[2025-12-20 00:00:00.000000Z]
      )

    assert [row] = report.rows
    assert row.abstained?
    assert row.abstention == :insufficient_history
    assert row.baseline.brier == nil
    assert row.induced.guard == nil

    assert report.summary.abstention_rate == 1.0
    assert report.summary.baseline.brier == nil
    assert report.summary.induced.refused == 1
  end

  test "cutoffs walk from :from to :to by :step_days" do
    cutoffs =
      HistoryBacktest.cutoffs_for(
        from: ~U[2025-12-01 00:00:00.000000Z],
        to: ~U[2025-12-20 00:00:00.000000Z],
        step_days: 7
      )

    assert cutoffs == [
             ~U[2025-12-01 00:00:00.000000Z],
             ~U[2025-12-08 00:00:00.000000Z],
             ~U[2025-12-15 00:00:00.000000Z]
           ]

    assert HistoryBacktest.cutoffs_for(
             from: ~U[2025-12-10 00:00:00.000000Z],
             to: ~U[2025-12-01 00:00:00.000000Z]
           ) == []

    assert HistoryBacktest.cutoffs_for([]) == []
  end

  test "an instance stored with the Elixir prefix is the same subject", %{tenant: tenant} do
    definition = definition!(tenant)

    # `ash_bpmn` writes the subject's module through `to_string/1`, so a real
    # instance carries the prefix while a spec names the module bare. Before
    # the readers normalised it, every forecast over real history saw nothing.
    instance =
      Instance
      |> Ash.Changeset.for_create(:create, %{
        subject_type: "Elixir." <> @subject_type,
        subject_id: Ash.UUID.generate(),
        execution_context: :live,
        definition_id: definition.id
      })
      |> Ash.create!(tenant: tenant, authorize?: false)

    event!(tenant, instance, :instance_started, ~U[2025-12-01 00:00:00.000000Z])
    event!(tenant, instance, :instance_completed, ~U[2025-12-02 00:00:00.000000Z])

    corpus =
      AshEnterprise.Forecast.Induce.corpus(
        tenant,
        @subject_type,
        ~U[2025-12-10 00:00:00.000000Z],
        7
      )

    assert Enum.map(corpus, & &1.subject_id) == [instance.id]

    assert AshEnterprise.Forecast.Cases.subject_types(@subject_type) == [
             @subject_type,
             "Elixir." <> @subject_type
           ]

    assert AshEnterprise.Forecast.Cases.subject_types("Elixir." <> @subject_type) == [
             "Elixir." <> @subject_type,
             @subject_type
           ]
  end

  # --- fixtures --------------------------------------------------------------

  defp seed!(tenant, definition, start_date, terminal_kind, terminal_date) do
    start = DateTime.new!(Date.from_iso8601!(start_date), ~T[00:00:00.000000], "Etc/UTC")

    instance =
      Instance
      |> Ash.Changeset.for_create(:create, %{
        subject_type: @subject_type,
        subject_id: Ash.UUID.generate(),
        execution_context: :live,
        definition_id: definition.id
      })
      |> Ash.create!(tenant: tenant, authorize?: false)

    event!(tenant, instance, :instance_started, start)

    if terminal_kind do
      at = DateTime.new!(Date.from_iso8601!(terminal_date), ~T[00:00:00.000000], "Etc/UTC")
      event!(tenant, instance, terminal_kind, at)
    end
  end

  defp event!(tenant, instance, kind, at) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind})
    |> Ash.Changeset.force_change_attribute(:recorded_at, at)
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp definition!(tenant) do
    Definition
    |> Ash.Changeset.for_create(:create, %{
      key: "forecast_history_#{System.unique_integer([:positive])}",
      name: "Forecast history test",
      xml:
        ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
          ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:forecast-history">) <>
          ~S(<process id="forecast_history" isExecutable="true">) <>
          ~S(<startEvent id="start"/><endEvent id="end"/>) <>
          ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
          ~S(</process></definitions>)
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end
end
