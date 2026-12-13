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

  A run states rates and the number of cases behind each. The nominal interval on
  them is computed here, from the run's own counts, to find out whether it would
  have covered what happened. Only an earned `Claim` could put it on a run.

  ## One score

  `score/2` is the only place a prediction meets what happened. This replay and
  `AshEnterprise.Forecast.HistoryBacktest` both use it, over the same question:
  how the case stood one horizon after the cutoff.

  ## Enough evidence

  A replay in which every run abstains is correct and shows nothing. So
  `summary.evidence` says whether the replay met the plan's bar for recorded
  history (§5 F1): at least four scored cutoffs, each with at least twenty
  comparable settled cases behind every probability it scored, and each at least
  one horizon after the one before, because overlapping windows score the same
  days twice. The spec's own `minimum_cases`
  cannot lower it. It counts rows and cannot tell a fixture from recorded work:
  whoever quotes it names the corpus.
  """

  alias AshEnterprise.Forecast.{ForecastRun, ForecastSpec, Runner}

  @required_cutoffs 4
  @required_cases 20

  @doc """
  Replays `cutoffs` for `spec`.

  Returns `{:ok, %{spec:, cutoffs:, rows:, summary:}}` where each row is one
  issued run and its review, with its metrics. `summary.unanswered` counts the open
  subjects that got no probability, in runs that answered and runs that did not.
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
          do: %{cutoff: row.cutoff, cases: row.metrics.cases}

    summary = rows |> summary() |> Map.put(:evidence, evidence(scored, spec.horizon_days))

    {:ok, %{spec: spec, cutoffs: length(cutoffs), rows: rows, summary: summary}}
  end

  @doc """
  One run's metrics against its review: `score/2` over the run's subjects, with
  whether the run abstained, and how many open subjects got no probability.
  """
  @spec metrics(ForecastRun.t(), AshEnterprise.Forecast.ForecastReview.t()) :: map()
  def metrics(%ForecastRun{} = run, review) do
    outcomes =
      for {partition, ids} <- review.outcomes, id <- ids, into: %{}, do: {id, partition}

    run
    |> Runner.answered()
    |> score(outcomes)
    |> Map.merge(%{
      abstained?: run.result == nil,
      abstention: run.abstention,
      unanswered: run.population["open"] - run.population["answered"]
    })
  end

  @doc """
  Scores answered subjects against how each one's case stood when the window after
  the cutoff closed, by instance id.

  Only a subject with a known outcome is scored: one that is missing from
  `outcomes`, or `"not_observed"` there, is left out and never counted as zero.
  `completed` is 1 and every other outcome is 0.

  * `brier` — the mean squared error.
  * `probability` — the mean probability, beside the `observed_rate`.
  * `interval` and `covered?` — the mean of the subjects' nominal intervals, and
    whether the observed rate falls inside it. The ends are averaged because
    subjects of similar ages rest on largely the same cases: treating them as
    independent would make the range too narrow. It checks a *nominal* claim; it
    is not a calibration.
  * `cases` — the fewest comparable cases behind any probability scored.
  """
  @spec score([map()], %{Ecto.UUID.t() => String.t()}) :: map()
  def score(answered, outcomes) do
    scored =
      for subject <- answered,
          outcome = Map.get(outcomes, subject["instance_id"], "not_observed"),
          outcome != "not_observed",
          do: {subject, if(outcome == "completed", do: 1.0, else: 0.0)}

    intervals =
      for {subject, _label} <- scored,
          do: Runner.wilson_interval(subject["outcomes"]["completed"], subject["sample_size"])

    low = intervals |> Enum.map(&elem(&1, 0)) |> mean()
    high = intervals |> Enum.map(&elem(&1, 1)) |> mean()
    observed_rate = scored |> Enum.map(&elem(&1, 1)) |> mean()

    %{
      observed_count: length(scored),
      probability: scored |> Enum.map(fn {subject, _} -> subject["probability"] end) |> mean(),
      observed_rate: observed_rate,
      brier: scored |> Enum.map(fn {s, label} -> (s["probability"] - label) ** 2 end) |> mean(),
      interval: if(scored != [], do: %{"low" => low, "high" => high}),
      covered?: if(scored != [], do: observed_rate >= low and observed_rate <= high),
      cases:
        scored |> Enum.map(fn {subject, _} -> subject["sample_size"] end) |> Enum.min(fn -> 0 end)
    }
  end

  defp summary(rows) do
    answered = Enum.reject(rows, & &1.metrics.abstained?)
    scored = Enum.filter(answered, &is_number(&1.metrics.brier))
    covered = Enum.filter(scored, &is_boolean(&1.metrics.covered?))

    %{
      cutoffs: length(rows),
      answered: length(answered),
      abstained: length(rows) - length(answered),
      unanswered: rows |> Enum.map(& &1.metrics.unanswered) |> Enum.sum(),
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
  each one's cutoff and the fewest settled cases behind any probability scored.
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
