defmodule AshEnterprise.Forecast.Backtest do
  @moduledoc """
  Rolling-origin replay (ADR 0098, F1): for each cutoff, issue the run from
  information at or before it only, then attach the observation once the
  window has closed. Nothing is fitted on the future.

  The report is the slice's gate: per cutoff, the baseline's Brier score, the
  observed rate against the candidate interval, and whether the run
  abstained. The summary keeps the two things a claim must not hide — the
  abstention rate and the coverage fraction over the runs that answered.

  ## The candidate interval is measured here, not issued

  A run states a rate and the number of cases behind it. The nominal interval on
  that rate is computed here, from the run's own counts, to find out whether it
  would have covered what happened. Only an earned `Claim` could put it on a run.

  ## Enough evidence

  A replay in which every run abstains is correct and shows nothing. So
  `summary.evidence` says whether the replay met the plan's bar for recorded
  history (§5 F1): at least four scored cutoffs, each resting on at least twenty
  settled cases, and each at least one horizon after the one before, because
  overlapping windows score the same days twice. The spec's own `minimum_cases`
  cannot lower it. It counts rows and cannot tell a fixture from recorded work:
  whoever quotes it names the corpus.
  """

  alias AshEnterprise.Forecast.{ForecastRun, ForecastSpec, Runner}

  @required_cutoffs 4
  @required_cases 20

  @doc """
  Replays `cutoffs` for `spec`.

  Returns `{:ok, %{spec:, cutoffs:, rows:, summary:}}` where each row is one
  issued run and its review, with its metrics.
  """
  @spec replay(ForecastSpec.t(), [DateTime.t()], keyword()) :: {:ok, map()}
  def replay(%ForecastSpec{} = spec, cutoffs, opts \\ []) do
    tenant = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor)

    rows =
      Enum.map(cutoffs, fn cutoff ->
        run = Runner.issue(spec, cutoff, tenant: tenant, actor: actor)

        {:ok, review} =
          Runner.review(run, tenant: tenant, actor: actor, observed_at: Runner.window_end(run))

        %{cutoff: cutoff, run: run, review: review, metrics: metrics(run, review)}
      end)

    scored =
      for row <- rows,
          is_number(row.metrics.brier),
          do: %{cutoff: row.cutoff, cases: row.run.population["cases"]}

    summary = rows |> summary() |> Map.put(:evidence, evidence(scored, spec.horizon_days))

    {:ok, %{spec: spec, cutoffs: length(cutoffs), rows: rows, summary: summary}}
  end

  @doc """
  One run's metrics against its review.

  `brier` is the mean squared error over the subjects whose outcome is
  observed (`completed` is 1; every other observed outcome is 0;
  `not_observed` is excluded, never counted as zero). `covered?` is whether
  the observed rate falls inside the nominal interval on the run's rate — a
  check on the interval's *nominal* claim, not a calibration.
  """
  @spec metrics(ForecastRun.t(), AshEnterprise.Forecast.ForecastReview.t()) :: map()
  def metrics(%ForecastRun{result: nil} = run, review) do
    %{
      abstained?: true,
      abstention: run.abstention,
      observed_count: observed_count(review),
      brier: nil,
      covered?: nil,
      observed_rate: nil
    }
  end

  def metrics(%ForecastRun{result: result} = run, review) do
    per_subject = Map.get(result, "per_subject", [])
    completed = MapSet.new(Map.get(review.outcomes, "completed", []))
    not_observed = MapSet.new(Map.get(review.outcomes, "not_observed", []))

    observed =
      Enum.reject(per_subject, fn subject ->
        MapSet.member?(not_observed, subject["instance_id"])
      end)

    brier = brier(observed, completed)

    observed_rate = rate(review)
    {low, high} = Runner.wilson_interval(run.population["successes"], run.population["cases"])
    covered? = if observed_rate, do: observed_rate >= low and observed_rate <= high

    %{
      abstained?: false,
      abstention: nil,
      observed_count: length(observed),
      brier: brier,
      covered?: covered?,
      observed_rate: observed_rate
    }
  end

  defp brier([], _completed), do: nil

  defp brier(subjects, completed) do
    total =
      Enum.sum(
        Enum.map(subjects, fn subject ->
          outcome = if MapSet.member?(completed, subject["instance_id"]), do: 1.0, else: 0.0
          :math.pow(subject["probability"] - outcome, 2)
        end)
      )

    total / length(subjects)
  end

  @doc """
  The observed success rate over a review's known subjects (`completed` over
  every partition but `not_observed`), or `nil` when nothing was observed.
  """
  @spec rate(AshEnterprise.Forecast.ForecastReview.t()) :: float() | nil
  def rate(review) do
    completed = length(Map.get(review.outcomes, "completed", []))
    total = observed_count(review)

    if total == 0, do: nil, else: completed / total
  end

  defp observed_count(review) do
    review.outcomes
    |> Map.delete("not_observed")
    |> Enum.map(fn {_partition, ids} -> length(ids) end)
    |> Enum.sum()
  end

  defp summary(rows) do
    answered = Enum.reject(rows, & &1.metrics.abstained?)
    scored = Enum.filter(answered, &is_number(&1.metrics.brier))
    covered = Enum.filter(scored, &is_boolean(&1.metrics.covered?))

    %{
      cutoffs: length(rows),
      answered: length(answered),
      abstained: length(rows) - length(answered),
      abstention_rate:
        if(rows == [], do: 0.0, else: (length(rows) - length(answered)) / length(rows)),
      mean_brier: mean(Enum.map(scored, & &1.metrics.brier)),
      coverage:
        if(covered == [],
          do: nil,
          else: Enum.count(covered, & &1.metrics.covered?) / length(covered)
        )
    }
  end

  @doc """
  Whether scored cutoffs meet the plan's bar for recorded history (§5 F1), from
  each one's cutoff and the number of settled cases behind its rate.
  """
  @spec evidence([%{cutoff: DateTime.t(), cases: non_neg_integer()}], pos_integer()) :: map()
  def evidence(scored, horizon_days) do
    counted =
      scored
      |> Enum.filter(&(&1.cases >= @required_cases))
      |> Enum.map(& &1.cutoff)
      |> Enum.sort(DateTime)
      |> Enum.reduce([], fn cutoff, kept ->
        if kept == [] or not overlap?(hd(kept), cutoff, horizon_days),
          do: [cutoff | kept],
          else: kept
      end)
      |> length()

    %{
      met?: counted >= @required_cutoffs,
      cutoffs: counted,
      required_cutoffs: @required_cutoffs,
      required_cases: @required_cases
    }
  end

  defp overlap?(earlier, later, horizon_days),
    do: DateTime.compare(later, DateTime.add(earlier, horizon_days, :day)) == :lt

  defp mean([]), do: nil

  defp mean(values) do
    Enum.sum(values) / length(values)
  end
end
