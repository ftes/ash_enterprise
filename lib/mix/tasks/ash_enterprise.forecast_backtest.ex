defmodule Mix.Tasks.AshEnterprise.ForecastBacktest do
  @shortdoc "Rolling-origin backtest over the tenant's recorded workflow history"

  @moduledoc """
  Asks the forecast question at historical cutoffs - from information at or
  before each only - then scores those predictions against what the
  instances went on to do. Writes nothing; the report is printed.

      mix ash_enterprise.forecast_backtest --tenant clinic-demo --from 2026-11-01 --to 2026-12-10
      mix ash_enterprise.forecast_backtest --tenant clinic-demo --from 2026-11-01 --to 2026-12-10 --json

  Options: `--tenant` (an organization's `unique_name`, default
  `clinic-demo`), `--subject-type` (default
  `AshEnterprise.Credentialing.Credential`), `--from` and `--to`
  (`YYYY-MM-DD`, UTC midnight; give both or neither - neither walks the
  span the tenant actually recorded), `--step-days` (7), `--horizon-days`
  (7), `--minimum-cases` (10), `--json`.

  Per cutoff it prints the open cases whose outcome is known, how many were
  excluded because the window after the cutoff has not closed yet, whether the
  baseline abstained, its mean probability and Brier, the Brier of the same-step
  contender (the baseline over cases that had also finished the same step last, for
  the open cases that has enough of them), the induced Brier, and the
  guard the induction seam recovered (`(baseline only)` when the baseline already
  was the best model, `(refused: reason)` when the history was too thin). The
  summary keeps the abstention rate, the open cases that got no probability
  because too few past cases reached their age, and the coverage fraction, and `evidence` says whether the history is enough to
  report a number from at all (plan §5 F1).

  `--json` prints the same report, and nothing below a warning is logged, so the
  output can be piped. A guard is a list of
  `{"feature": ..., "value": ...}`, all of which must hold: `[]` is the baseline
  itself, and `null` a refusal, with `refused` giving its `reason` and, when the
  history was too thin, the number of `cases` there were. `summary.guards` lists
  each guard with the number of `cutoffs` that chose it.
  """

  use Mix.Task

  require Ash.Query

  alias AshEnterprise.Accounts.Organization
  alias AshEnterprise.Forecast.HistoryBacktest
  alias AshEnterprise.Mix.Helpers

  @requirements ["app.config"]

  @subject_type "AshEnterprise.Credentialing.Credential"

  @impl Mix.Task
  def run(argv) do
    opts = parse!(argv)
    Helpers.boot_repo()
    # The log shares stdout with the JSON, and dev logs every query.
    if opts[:json], do: Logger.configure(level: :warning)
    tenant = tenant!(opts[:tenant] || "clinic-demo")
    report = report!(tenant, opts[:subject_type] || @subject_type, report_opts(opts))

    if opts[:json] do
      IO.puts(report |> for_json() |> Jason.encode!(pretty: true))
    else
      print(report)
    end
  end

  defp parse!(argv) do
    {opts, _rest} =
      OptionParser.parse!(argv,
        strict: [
          tenant: :string,
          subject_type: :string,
          from: :string,
          to: :string,
          step_days: :integer,
          horizon_days: :integer,
          minimum_cases: :integer,
          json: :boolean
        ]
      )

    opts
  end

  defp report!(tenant, subject_type, report_opts) do
    case HistoryBacktest.rolling(tenant.id, subject_type, report_opts) do
      {:ok, report} -> report
      {:error, reason} -> Mix.raise("the backtest could not run: #{inspect(reason)}")
    end
  end

  defp report_opts(opts) do
    maybe_window(
      [
        step_days: opts[:step_days] || 7,
        horizon_days: opts[:horizon_days] || 7,
        minimum_cases: opts[:minimum_cases] || 10
      ],
      opts
    )
  end

  # JSON has no tuples and only string keys, and the report holds its guards and
  # refusals as tuples, and counts guards in a map keyed by them.
  defp for_json(report) do
    report
    |> Map.update!(:rows, fn rows -> Enum.map(rows, &row_for_json/1) end)
    |> update_in([:summary, :guards], fn guards ->
      for {guard, count} <- guards, do: %{guard: guard_for_json(guard), cutoffs: count}
    end)
  end

  defp row_for_json(row) do
    Map.update!(row, :induced, fn induced ->
      induced
      |> Map.update!(:guard, &guard_for_json/1)
      |> Map.replace_lazy(:refused, &refusal_for_json/1)
    end)
  end

  defp guard_for_json(nil), do: nil

  defp guard_for_json(guard),
    do: Enum.map(guard, fn {:has, name, value} -> %{feature: name, value: value} end)

  defp refusal_for_json({reason, cases}), do: %{reason: reason, cases: cases}
  defp refusal_for_json(reason), do: %{reason: reason}

  defp print(report) do
    Mix.shell().info("""
    #{report.subject_type} · #{report.cutoffs} cutoff(s) · horizon #{report.horizon_days}d · minimum #{report.minimum_cases} settled case(s) of the same age
    """)

    Mix.shell().info(
      Enum.map_join(report.rows, "\n", fn row ->
        [
          Calendar.strftime(row.cutoff, "%Y-%m-%d"),
          pad(row.open),
          pad(row.excluded_pending),
          pad(row.abstained?),
          pad(row.baseline.probability),
          pad(row.baseline.brier),
          pad(row.same_step.brier),
          pad(row.induced.brier),
          describe(row.induced)
        ]
        |> Enum.join("  ")
      end)
    )

    summary = report.summary

    Mix.shell().info("""
    Summary
      cutoffs          #{summary.cutoffs} · answered #{summary.answered} · abstention rate #{format_rate(summary.abstention_rate)} · population #{summary.population} · unanswered #{summary.unanswered}
      baseline         brier #{format_number(summary.baseline.brier)} · coverage #{format_rate(summary.baseline.coverage)} over #{summary.baseline.coverage_measured} measured cutoff(s)
      same step        #{format_same_step(summary.same_step)}
      induced          brier #{format_number(summary.induced.brier)} over #{summary.induced.cutoffs} cutoff(s) · improves on #{summary.induced.improves} · refused at #{summary.induced.refused}
      guards           #{format_guards(summary.guards)}
      evidence         #{format_evidence(summary.evidence)}
      same-step evidence  #{format_evidence(summary.same_step.evidence)}
    """)
  end

  defp format_same_step(same_step) do
    "brier #{format_number(same_step.brier)} against the baseline's " <>
      "#{format_number(same_step.baseline_brier)} on the same cases, over " <>
      "#{same_step.cutoffs} cutoff(s) · improves on #{same_step.improves} · " <>
      "unanswered #{same_step.unanswered}"
  end

  defp format_evidence(evidence) do
    verdict = if evidence.met?, do: "enough", else: "not enough"

    "#{verdict} · #{evidence.cutoffs} separate cutoff(s) over at least " <>
      "#{evidence.required_cases} settled cases, #{evidence.required_cutoffs} needed"
  end

  defp describe(%{guard: nil, refused: reason}), do: "(refused: #{inspect(reason)})"
  defp describe(%{guard: []}), do: "(#{format_guard([])})"
  defp describe(%{guard: guard}), do: format_guard(guard)

  defp format_guard([]), do: "baseline only"

  defp format_guard(guard) do
    Enum.map_join(guard, " and ", fn {:has, name, value} ->
      "#{name} == #{format_value(value)}"
    end)
  end

  defp format_guards(guards) when map_size(guards) == 0, do: "none"

  defp format_guards(guards) do
    Enum.map_join(guards, ", ", fn {guard, count} ->
      "#{format_guard(guard)} × #{count}"
    end)
  end

  defp format_value(value) when is_boolean(value), do: to_string(value)
  defp format_value(value), do: inspect(value)

  defp format_rate(nil), do: "-"
  defp format_rate(rate), do: "#{Float.round(rate, 3)}"

  defp format_number(nil), do: "-"
  defp format_number(number), do: "#{Float.round(number, 3)}"

  defp pad(nil), do: "-"
  defp pad(true), do: "yes"
  defp pad(false), do: "no"
  defp pad(number) when is_float(number), do: "#{Float.round(number, 2)}"
  defp pad(other), do: to_string(other)

  defp tenant!(slug) do
    Organization
    |> Ash.Query.filter(unique_name == ^slug)
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil -> Mix.raise("no organization has the unique_name #{inspect(slug)}")
      organization -> organization
    end
  end

  defp maybe_window(report_opts, opts) do
    case {opts[:from], opts[:to]} do
      {nil, nil} ->
        report_opts

      {from, to} when is_binary(from) and is_binary(to) ->
        report_opts ++ [from: date!(from, :from), to: date!(to, :to)]

      _ ->
        Mix.raise("--from and --to go together (YYYY-MM-DD), or neither")
    end
  end

  defp date!(value, key) do
    case Date.from_iso8601(value) do
      {:ok, date} -> DateTime.new!(date, ~T[00:00:00.000000], "Etc/UTC")
      {:error, _} -> Mix.raise("--#{key} must be a date like 2026-11-01, got #{inspect(value)}")
    end
  end
end
