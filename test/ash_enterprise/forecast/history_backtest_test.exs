defmodule AshEnterprise.Forecast.HistoryBacktestTest do
  @moduledoc """
  The rolling backtest scores a cutoff's prediction against what the open
  instances went on to do in the window after it - never against what was known
  at the cutoff - and excludes a cutoff whose window has not closed by the
  observation instant rather than counting failures. It gives the same numbers
  as the replay of issued runs.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import ExUnit.CaptureIO, only: [capture_io: 1]

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{Backtest, ForecastSpec, HistoryBacktest}
  alias Mix.Tasks.AshEnterprise.ForecastBacktest

  @subject_type "AshEnterprise.Credentialing.Credential"

  setup do
    admin = tenant!()
    %{tenant: admin.tenant, slug: admin.organization.unique_name}
  end

  test "scores each cutoff against the outcomes the instances went on to have", %{tenant: tenant} do
    definition = definition!(tenant)

    # Both still open at six days; one completes in the week after, and the
    # process answers "no" to the other.
    seed!(tenant, definition, "2025-12-01", :instance_completed, "2025-12-09")
    seed!(tenant, definition, "2025-12-01", :instance_errored, "2025-12-10")
    # Nine days from start to end, three from the first cutoff to the end.
    seed!(tenant, definition, "2026-01-04", :instance_completed, "2026-01-13")
    # Open at the second and third cutoffs, and never ends.
    seed!(tenant, definition, "2026-01-11", nil, nil)

    {:ok, report} =
      HistoryBacktest.rolling(tenant, @subject_type,
        cutoffs: [
          ~U[2026-01-10 00:00:00.000000Z],
          ~U[2026-01-17 00:00:00.000000Z],
          ~U[2026-01-24 00:00:00.000000Z]
        ],
        horizon_days: 7,
        minimum_cases: 2,
        observed_at: ~U[2026-01-25 00:00:00.000000Z]
      )

    [first, second, third] = report.rows

    # The open case completes within a week of the cutoff, though not within a
    # week of its start. The question is about the cutoff, so it is a success.
    assert first.open == 1
    assert first.excluded_pending == 0
    assert first.baseline.probability == 0.5
    assert first.baseline.observed_rate == 1.0
    assert_in_delta first.baseline.brier, 0.25, 1.0e-9

    # A week later that case is history: two of the three cases that reached six
    # days completed in the next seven. The one open now does not.
    assert second.open == 1
    assert second.baseline.probability == 2 / 3
    assert_in_delta second.baseline.brier, :math.pow(2 / 3, 2), 1.0e-9

    # The third window closes after the observation instant, so it labels nothing;
    # and no past case was still open at thirteen days, so it abstains too.
    assert %{open: 0, excluded_pending: 1, unanswered: 1, abstained?: true} = third

    assert report.summary.cutoffs == 3
    assert report.summary.answered == 2
    assert report.summary.population == 2
    assert report.summary.unanswered == 1

    # Two cutoffs scored, over two or three cases: not enough evidence.
    assert %{met?: false, cutoffs: 0} = report.summary.evidence

    # With no window given it walks the span the tenant actually recorded:
    # 12-01 (the earliest start) to 01-13 (the latest event), weekly.
    {:ok, walked} =
      HistoryBacktest.rolling(tenant, @subject_type, observed_at: ~U[2026-01-25 00:00:00.000000Z])

    cutoffs = Enum.map(walked.rows, & &1.cutoff)
    assert length(cutoffs) == 7
    assert hd(cutoffs) == ~U[2025-12-01 00:00:00.000000Z]
    assert List.last(cutoffs) == ~U[2026-01-12 00:00:00.000000Z]
  end

  test "it gives the same numbers as the replay of issued runs", %{tenant: tenant} do
    shapes = [
      {:instance_completed, 3, 0},
      {:instance_completed, 9, 0},
      {:instance_errored, 12, 0},
      {:instance_completed, 20, 0},
      {:instance_failed, 45, 0}
    ]

    log!(tenant, definition!(tenant), 0..69, &Enum.at(shapes, rem(&1, 5)))

    cutoffs =
      for day <- [0, 7, 14, 21], do: DateTime.add(~U[2025-12-20 00:00:00.000000Z], day, :day)

    spec =
      ForecastSpec
      |> Ash.Changeset.for_create(:declare, %{
        key: "history_test.success_7d",
        question: "Will an open case reach terminal success within 7 days?",
        subject_type: @subject_type,
        horizon_days: 7,
        minimum_cases: 5
      })
      |> Ash.create!(tenant: tenant, authorize?: false)

    {:ok, replay} = Backtest.replay(spec, cutoffs, tenant: tenant)

    {:ok, walk} =
      HistoryBacktest.rolling(tenant, @subject_type,
        cutoffs: cutoffs,
        minimum_cases: 5,
        observed_at: ~U[2026-03-01 00:00:00.000000Z]
      )

    for {issued, walked} <- Enum.zip(replay.rows, walk.rows) do
      assert walked.baseline ==
               Map.take(issued.metrics, [
                 :probability,
                 :interval,
                 :brier,
                 :observed_rate,
                 :covered?
               ])

      assert is_number(walked.baseline.brier)
      assert walked.cases == issued.metrics.cases
      assert walked.unanswered == issued.metrics.unanswered

      # Nothing distinguishes these cases, so the search keeps the baseline, and
      # the induced answer is the baseline's.
      assert walked.induced.guard == []
      assert walked.induced.brier == walked.induced.baseline_brier
      refute walked.induced.improves?
    end

    # The oldest cases have too few to compare with, and both reports say so.
    assert walk.summary.unanswered > 0
    assert walk.summary.unanswered == replay.summary.unanswered
    assert walk.summary.evidence == replay.summary.evidence
  end

  test "a guard that separates the open cases beats the baseline at their own ages", %{
    tenant: tenant
  } do
    # Every case lasts past a week. Depth 0 then completes, depth 3 never does.
    log!(tenant, definition!(tenant), 0..69, fn n ->
      if rem(n, 2) == 0,
        do: {:instance_completed, 9, 0},
        else: {:instance_errored, 12, 3}
    end)

    {:ok, %{rows: [row]}} =
      HistoryBacktest.rolling(tenant, @subject_type,
        cutoffs: [~U[2025-12-28 00:00:00.000000Z]],
        minimum_cases: 5,
        observed_at: ~U[2026-03-01 00:00:00.000000Z]
      )

    assert [{:has, :trigger_depth, depth}] = row.induced.guard
    assert depth in [0, 3]
    assert row.induced.improves?

    # A depth-0 case completes in the next week only once it is two days old, so
    # depth and age together settle every one: what is left is the smoothing.
    assert row.induced.brier < 0.01
  end

  test "the task's --json carries every guard and every refusal", %{tenant: tenant, slug: slug} do
    log!(tenant, definition!(tenant), 0..69, fn n ->
      if rem(n, 2) == 0,
        do: {:instance_completed, 9, 0},
        else: {:instance_errored, 12, 3}
    end)

    # The first cutoff has too little history, the middle ones find a guard, and at
    # the last no case is open.
    args = ~w(--tenant #{slug} --from 2025-11-02 --to 2026-02-01 --step-days 7 --minimum-cases 5)

    output = capture_io(fn -> ForecastBacktest.run(args ++ ["--json"]) end)
    assert %{"rows" => rows, "summary" => summary} = Jason.decode!(output)

    assert hd(rows)["cutoff"] == "2025-11-02T00:00:00.000000Z"

    assert hd(rows)["induced"]["guard"] == nil
    assert hd(rows)["induced"]["refused"] == %{"reason" => "insufficient_discovery", "cases" => 0}

    assert List.last(rows)["induced"]["refused"] == %{"reason" => "no_open_subjects"}

    guards = for %{"induced" => %{"guard" => [_ | _] = guard}} <- rows, do: guard
    assert [[%{"feature" => "trigger_depth", "value" => depth}] | _] = guards
    assert depth in [0, 3]

    # The summary counts the same guards, one entry each.
    searched = for %{"induced" => %{"guard" => guard}} when is_list(guard) <- rows, do: guard

    assert Map.new(summary["guards"], &{&1["guard"], &1["cutoffs"]}) ==
             Enum.frequencies(searched)
  end

  test "the printed summary names the baseline when no guard beats it", %{
    tenant: tenant,
    slug: slug
  } do
    # Every case has the same trigger depth, so no guard can separate them.
    log!(tenant, definition!(tenant), 0..69, fn n ->
      if rem(n, 2) == 0,
        do: {:instance_completed, 9, 0},
        else: {:instance_errored, 12, 0}
    end)

    args = ~w(--tenant #{slug} --from 2025-12-28 --to 2025-12-28 --minimum-cases 5)
    output = capture_io(fn -> ForecastBacktest.run(args) end)

    assert output =~ ~r/^2025-12-28 .*\(baseline only\)$/m
    assert output =~ ~r/^  guards +baseline only × 1$/m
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

  # Cases that start a day apart, each ending `days` after its start.
  defp log!(tenant, definition, range, shape) do
    for n <- range do
      {kind, days, depth} = shape.(n)
      start = Date.add(~D[2025-11-01], n)
      ended = Date.to_iso8601(Date.add(start, days))
      seed!(tenant, definition, Date.to_iso8601(start), kind, ended, depth)
    end
  end

  defp seed!(tenant, definition, start_date, terminal_kind, terminal_date, depth \\ 0) do
    start = DateTime.new!(Date.from_iso8601!(start_date), ~T[00:00:00.000000], "Etc/UTC")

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
