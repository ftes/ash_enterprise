defmodule AshEnterprise.Forecast.HistoryBacktest do
  @moduledoc """
  Rolling-origin backtest over the tenant's own recorded history (ADR 0098,
  plan §6): at each cutoff, predict the cases that were open then from
  information at or before it, then score those predictions against what the
  cases went on to do.

  Predictions read events at or before the cutoff only. Labels read
  everything - scoring against the future is what a backtest is. The label is
  how the case stood one horizon after the **cutoff**, which is what an issued
  run predicts and its review observes, and a cutoff whose window has not closed
  by `:observed_at` labels nothing rather than counting failures. **Nothing is
  written.**

  The prediction is `Runner.predict/2` and the score is `Backtest.score/2`, the
  same two functions `AshEnterprise.Forecast.Backtest` replays issued runs
  through, so the two backtests give the same numbers for the same cutoff.

  What a case is, and how it ended, is `AshEnterprise.Forecast.Cases`' answer, as
  it is for an issued run. `summary.evidence` says whether the walk met the
  plan's bar for recorded history (`AshEnterprise.Forecast.Backtest.evidence/2`).

  `Compare` measures one split. This walks many cutoffs over the real log and
  reports the two numbers a claim must not hide: the abstention rate, and the
  coverage fraction over the cutoffs that answered. It also reports the guard
  the induction seam recovered at each cutoff, where `[]` means "the baseline
  was already the best model there" and a nil guard means the search refused
  (too little history, or no case open).

  ## The induced contender

  It answers the same question from the same cases as the baseline. The guard is
  chosen once per cutoff, over the cases comparable at the median age of those
  open then; each subject's rate is then fitted inside that guard over the cases
  comparable at its own age. An empty guard is therefore the baseline itself,
  smoothed. The subjects the baseline abstained on are scored for neither.

  ## The same-step contender

  The baseline compares an open case with every case that reached its age. This one
  also asks that they had finished the same step last (`Cases.last_step/2`) at that
  age, and is otherwise the baseline: the same rate, the same minimum, the same
  score. A step is told apart by its process key and node, so a new version of a
  definition keeps its history. Cases with no step recorded are compared with each
  other, so over a log without steps it is the baseline itself.

  Fewer past cases are alike, so it leaves more open cases unanswered. Its
  `baseline_brier` is the baseline's over exactly the cases it did answer, and
  `improves?` compares those two; the row's own baseline covers more cases. Its
  `evidence` is judged on its own, thinner history.
  """

  alias AshEnterprise.Forecast.{Backtest, Cases, Induce, RuleScorer, RuleSpace, Runner}

  @seconds_per_day 86_400

  @doc """
  Walks `cutoffs` (or `from`/`to`/`step_days`) for `subject_type` in `tenant`.

  Options: `:cutoffs` (list of `DateTime`), or `:from`, `:to`, `:step_days`
  (7); `:horizon_days` (7), `:minimum_cases` (10), `:seed` (0),
  `:observed_at` (now).
  """
  @spec rolling(term(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def rolling(tenant, subject_type, opts \\ []) do
    horizon = Keyword.get(opts, :horizon_days, 7)
    minimum = Keyword.get(opts, :minimum_cases, 10)
    observed_at = Keyword.get(opts, :observed_at, DateTime.utc_now())
    history = Cases.load(subject_type, tenant)
    definitions = Induce.definition_keys(tenant, history.instances)
    cutoffs = resolve_cutoffs(opts, history)
    later = Cases.at(history, observed_at)

    # The case each instance had become by the observation instant.
    later = for c <- later, id <- c.instance_ids, into: %{}, do: {id, c}

    walk = %{
      history: history,
      definitions: definitions,
      later: later,
      horizon: horizon,
      minimum: minimum,
      observed_at: observed_at,
      seed: Keyword.get(opts, :seed, 0)
    }

    if cutoffs == [] do
      {:error, :no_cutoffs}
    else
      rows = Enum.map(cutoffs, &row(&1, walk))
      evidence = rows |> Enum.filter(& &1.baseline.brier) |> Backtest.evidence(horizon)

      step_evidence =
        for(
          %{cutoff: cutoff, same_step: %{brier: brier, cases: n}} <- rows,
          brier,
          do: %{cutoff: cutoff, cases: n}
        )
        |> Backtest.evidence(horizon)

      {:ok,
       %{
         subject_type: subject_type,
         cutoffs: length(cutoffs),
         horizon_days: horizon,
         minimum_cases: minimum,
         rows: rows,
         summary:
           rows
           |> summary()
           |> Map.put(:evidence, evidence)
           |> put_in([:same_step, :evidence], step_evidence)
       }}
    end
  end

  @doc """
  Weekly cutoffs across the span the tenant actually recorded: from the
  earliest `:instance_started` to the latest event, every `:step_days` days.

  This is what "point the backtest at the real history" means with no window
  given - a tenant with hours of history and a weekly horizon gets one
  cutoff and an abstention, which is the honest answer, not a number.
  """
  @spec cutoffs_for_history(Cases.log(), pos_integer()) :: [DateTime.t()]
  def cutoffs_for_history(history, step_days \\ 7) do
    starts = for event <- history.events, event.kind == :instance_started, do: event.recorded_at
    times = Enum.map(history.events, & &1.recorded_at)

    case {starts, times} do
      {[], _} ->
        []

      {starts, times} ->
        from = Enum.min_by(starts, &DateTime.to_unix(&1, :microsecond))
        to = Enum.max_by(times, &DateTime.to_unix(&1, :microsecond))

        Stream.iterate(from, &DateTime.add(&1, step_days * @seconds_per_day, :second))
        |> Enum.take_while(&(DateTime.compare(&1, to) != :gt))
    end
  end

  @doc """
  Cutoffs from `:from` to `:to` every `:step_days` days: `:from` included,
  `:to` included when the step lands on it. `[]` when the window is not
  given or inverted.
  """
  @spec cutoffs_for(keyword()) :: [DateTime.t()]
  def cutoffs_for(opts) do
    from = Keyword.get(opts, :from)
    to = Keyword.get(opts, :to)
    step = Keyword.get(opts, :step_days, 7)

    if match?(%DateTime{}, from) and match?(%DateTime{}, to) and is_integer(step) and step > 0 do
      Stream.iterate(from, &DateTime.add(&1, step * @seconds_per_day, :second))
      |> Enum.take_while(&(DateTime.compare(&1, to) != :gt))
    else
      []
    end
  end

  defp resolve_cutoffs(opts, history) do
    cond do
      is_list(Keyword.get(opts, :cutoffs)) ->
        Keyword.get(opts, :cutoffs)

      match?({%DateTime{}, %DateTime{}}, {Keyword.get(opts, :from), Keyword.get(opts, :to)}) ->
        cutoffs_for(opts)

      true ->
        cutoffs_for_history(history, Keyword.get(opts, :step_days, 7))
    end
  end

  # --- one cutoff ------------------------------------------------------------

  defp row(cutoff, walk) do
    cases = Cases.at(walk.history, cutoff)
    snapshot = Runner.snapshot(cases, cutoff, walk.horizon)
    prediction = Runner.predict(snapshot, walk.minimum)
    answered = Runner.answered(prediction)

    observed = Map.new(snapshot, &{&1.id, observed_outcome(walk.later[&1.id], cutoff, walk)})
    excluded = Enum.frequencies(Map.values(observed))

    labels =
      for {id, outcome} <- observed,
          outcome not in [:pending, :unknown],
          into: %{},
          do: {id, outcome}

    outcomes = Map.new(labels, fn {id, part} -> {id, to_string(part)} end)
    score = Backtest.score(answered, outcomes)

    %{
      cutoff: cutoff,
      open: map_size(labels),
      unanswered: length(snapshot) - length(answered),
      cases: score.cases,
      excluded_pending: Map.get(excluded, :pending, 0),
      excluded_unknown: Map.get(excluded, :unknown, 0),
      abstained?: Map.has_key?(prediction, :abstention),
      abstention: Map.get(prediction, :abstention),
      baseline: Map.take(score, [:probability, :interval, :brier, :observed_rate, :covered?]),
      same_step: same_step(cases, answered, outcomes, cutoff, walk),
      induced:
        induced(snapshot, Enum.map(answered, & &1["instance_id"]), labels, cases, cutoff, walk)
    }
  end

  # Not started by the observation instant, so nothing about it is settled.
  defp observed_outcome(nil, _cutoff, _walk), do: :pending

  defp observed_outcome(later, cutoff, walk),
    do: Cases.outcome(later, cutoff, walk.horizon, walk.observed_at)

  defp same_step(cases, baseline_answered, outcomes, cutoff, walk) do
    snapshot =
      Runner.snapshot(cases, cutoff, walk.horizon, fn open, past, age ->
        step(open, cutoff, walk) ==
          step(past, DateTime.add(past.started_at, age, :microsecond), walk)
      end)

    answered = snapshot |> Runner.predict(walk.minimum) |> Runner.answered()
    ids = MapSet.new(answered, & &1["instance_id"])
    score = Backtest.score(answered, outcomes)

    # The baseline answered every one of these: its history holds at least as many cases.
    baseline =
      baseline_answered
      |> Enum.filter(&MapSet.member?(ids, &1["instance_id"]))
      |> Backtest.score(outcomes)

    %{
      brier: score.brier,
      baseline_brier: baseline.brier,
      improves?: score.brier != nil and score.brier < baseline.brier,
      cases: score.cases,
      unanswered: length(snapshot) - length(answered)
    }
  end

  defp step(case_item, at, walk) do
    with {definition_id, node_id} <- Cases.last_step(case_item, at),
         do: {Map.get(walk.definitions, definition_id, definition_id), node_id}
  end

  defp induced([], _answered, _labels, _cases, _cutoff, _walk), do: refused(:no_open_subjects)

  defp induced(snapshot, answered, labels, cases, cutoff, walk) do
    discovery = examples(cases, median(Enum.map(snapshot, & &1.age)), cutoff, walk)

    if length(discovery) < walk.minimum do
      refused({:insufficient_discovery, length(discovery)})
    else
      guard =
        Induce.with_context(discovery, &Induce.discover(&1, seed: walk.seed).winner.candidate)

      by_id = Map.new(cases, &{&1.id, &1})

      errors =
        for subject <- snapshot,
            subject.id in answered,
            outcome = labels[subject.id],
            do:
              errors(
                guard,
                by_id[subject.id],
                outcome,
                examples(cases, subject.age, cutoff, walk),
                walk
              )

      brier = errors |> Enum.map(&elem(&1, 0)) |> mean()
      baseline_brier = errors |> Enum.map(&elem(&1, 1)) |> mean()

      %{
        guard: guard,
        brier: brier,
        baseline_brier: baseline_brier,
        improves?: brier != nil and brier < baseline_brier
      }
    end
  end

  defp refused(reason),
    do: %{guard: nil, brier: nil, baseline_brier: nil, improves?: false, refused: reason}

  # One subject's squared error under the guard and under the baseline, both fitted
  # on the cases comparable at its own age.
  defp errors(guard, case_item, outcome, comparable, walk) do
    described = Induce.describe(case_item, outcome, walk.definitions)
    label = RuleScorer.label(described)

    Induce.with_context(comparable, fn context ->
      {(RuleSpace.fitted_probability(guard, described, context) - label) ** 2,
       (RuleSpace.baseline_probability(context) - label) ** 2}
    end)
  end

  defp examples(cases, age, cutoff, walk) do
    cases |> Cases.comparable(age, walk.horizon, cutoff) |> Induce.examples(walk.definitions)
  end

  defp median(ages), do: ages |> Enum.sort() |> Enum.at(div(length(ages), 2))

  # --- the report ------------------------------------------------------------

  defp summary(rows) do
    answered = Enum.reject(rows, & &1.abstained?)
    induced_rows = Enum.filter(rows, &is_number(&1.induced.brier))
    step_rows = rows |> Enum.map(& &1.same_step) |> Enum.filter(&is_number(&1.brier))
    covered = answered |> Enum.map(& &1.baseline.covered?) |> Enum.reject(&is_nil/1)

    %{
      cutoffs: length(rows),
      answered: length(answered),
      abstention_rate: rate(length(rows) - length(answered), length(rows)),
      population: rows |> Enum.map(& &1.open) |> Enum.sum(),
      unanswered: rows |> Enum.map(& &1.unanswered) |> Enum.sum(),
      baseline: %{
        brier: mean(Enum.map(answered, & &1.baseline.brier)),
        coverage: mean(Enum.map(covered, &if(&1, do: 1.0, else: 0.0))),
        coverage_measured: length(covered)
      },
      same_step: %{
        cutoffs: length(step_rows),
        brier: mean(Enum.map(step_rows, & &1.brier)),
        baseline_brier: mean(Enum.map(step_rows, & &1.baseline_brier)),
        improves: Enum.count(step_rows, & &1.improves?),
        unanswered: rows |> Enum.map(& &1.same_step.unanswered) |> Enum.sum()
      },
      induced: %{
        cutoffs: length(induced_rows),
        brier: mean(Enum.map(induced_rows, & &1.induced.brier)),
        improves: Enum.count(induced_rows, & &1.induced.improves?),
        refused: Enum.count(rows, &(&1.induced.guard == nil))
      },
      guards:
        rows
        |> Enum.map(& &1.induced.guard)
        |> Enum.reject(&is_nil/1)
        |> Enum.frequencies()
    }
  end

  # --- arithmetic ------------------------------------------------

  defp rate(_n, 0), do: nil
  defp rate(numerator, denominator), do: numerator / denominator

  defp mean([]), do: nil

  defp mean(values) do
    case Enum.reject(values, &is_nil/1) do
      [] -> nil
      kept -> Enum.sum(kept) / length(kept)
    end
  end
end
