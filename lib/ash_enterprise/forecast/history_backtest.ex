defmodule AshEnterprise.Forecast.HistoryBacktest do
  @moduledoc """
  Rolling-origin backtest over the tenant's own recorded history (ADR 0098,
  plan §6): at each cutoff, predict the instances that were open then from
  information at or before it, then score those predictions against what the
  instances went on to do.

  Predictions read events at or before the cutoff only. Labels read
  everything - scoring against the future is what a backtest is - and an
  instance whose own observation window has not closed by `:observed_at` is
  excluded rather than counted as a failure. **Nothing is written.**

  `Compare` measures one split. This walks many cutoffs over the real log and
  reports the two numbers a claim must not hide: the abstention rate, and the
  coverage fraction over the cutoffs that answered. It also reports the guard
  the induction seam recovered at each cutoff, where `[]` means "the baseline
  was already the best model there" and a nil guard means the search refused
  (too little history to split).

  Cost: one corpus read per cutoff for the induced contender, in addition to
  the single load of instances and events this module does once.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{Induce, RuleSpace, Runner}

  @seconds_per_day 86_400

  @doc """
  Walks `cutoffs` (or `from`/`to`/`step_days`) for `subject_type` in `tenant`.

  Options: `:cutoffs` (list of `DateTime`), or `:from`, `:to`, `:step_days`
  (7); `:horizon_days` (7), `:minimum_cases` (10), `:holdout_days` (7),
  `:seed` (0), `:observed_at` (now).
  """
  @spec rolling(term(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def rolling(tenant, subject_type, opts \\ []) do
    horizon = Keyword.get(opts, :horizon_days, 7)
    minimum = Keyword.get(opts, :minimum_cases, 10)
    observed_at = Keyword.get(opts, :observed_at, DateTime.utc_now())
    history = load(tenant, subject_type)
    cutoffs = resolve_cutoffs(opts, history)

    if cutoffs == [] do
      {:error, :no_cutoffs}
    else
      rows =
        Enum.map(cutoffs, fn cutoff ->
          row(tenant, subject_type, cutoff, history, horizon, minimum, observed_at, opts)
        end)

      {:ok,
       %{
         subject_type: subject_type,
         cutoffs: length(cutoffs),
         horizon_days: horizon,
         minimum_cases: minimum,
         rows: rows,
         summary: summary(rows)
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
  @spec cutoffs_for_history(map(), pos_integer()) :: [DateTime.t()]
  def cutoffs_for_history(history, step_days \\ 7) do
    starts =
      for {_id, evs} <- history.by_instance,
          start = earliest(evs, :instance_started),
          start != nil,
          do: start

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

  defp row(tenant, subject_type, cutoff, history, horizon, minimum, observed_at, opts) do
    events = Enum.reject(history.events, &(DateTime.compare(&1.recorded_at, cutoff) == :gt))
    snapshot = Runner.snapshot(events, cutoff, horizon)
    prediction = Runner.predict(snapshot, minimum)

    open = MapSet.new(snapshot.open)

    observed =
      history.instances
      |> Enum.filter(&MapSet.member?(open, &1.id))
      |> Enum.map(fn instance ->
        evs = Map.get(history.by_instance, instance.id, [])
        start = earliest(evs, :instance_started)
        terminal = earliest(evs, Runner.terminal_kinds())
        completed = earliest(evs, :instance_completed)
        {instance, start, Runner.outcome(start, terminal, completed, horizon, observed_at)}
      end)

    pending = Enum.count(observed, fn {_, _, outcome} -> outcome == :pending end)
    labelled = Enum.reject(observed, fn {_, _, outcome} -> outcome == :pending end)

    %{
      cutoff: cutoff,
      open: length(labelled),
      excluded_pending: pending,
      abstained?: Map.has_key?(prediction, :abstention),
      abstention: Map.get(prediction, :abstention),
      baseline: baseline_metrics(prediction, labelled),
      induced: induced(tenant, subject_type, cutoff, labelled, history, horizon, minimum, opts)
    }
  end

  defp baseline_metrics(%{abstention: _}, _labelled), do: empty_metrics()

  defp baseline_metrics(%{result: result}, labelled) do
    probability = result["probability"]
    interval = result["interval"]
    labels = labels(labelled)
    observed_rate = mean(labels)

    %{
      probability: probability,
      interval: interval,
      brier: mean(Enum.map(labels, &squared_error(probability, &1))),
      observed_rate: observed_rate,
      covered?: covered?(interval, observed_rate)
    }
  end

  defp empty_metrics do
    %{probability: nil, interval: nil, brier: nil, observed_rate: nil, covered?: nil}
  end

  defp induced(tenant, subject_type, cutoff, labelled, history, horizon, minimum, opts) do
    split_at =
      DateTime.add(cutoff, -Keyword.get(opts, :holdout_days, 7) * @seconds_per_day, :second)

    case Induce.search(tenant, subject_type,
           cutoff: cutoff,
           split_at: split_at,
           horizon_days: horizon,
           minimum_cases: minimum,
           seed: Keyword.get(opts, :seed, 0)
         ) do
      {:ok, report} ->
        context = fit_context(tenant, subject_type, cutoff, horizon, split_at)

        try do
          probabilities =
            Enum.map(labelled, fn {instance, start, outcome} ->
              case_item = %{
                subject_id: instance.id,
                started_at: start,
                outcome: outcome,
                triples:
                  Induce.triples(instance, Map.get(history.definitions, instance.definition_id))
              }

              RuleSpace.fitted_probability(report.guard, case_item, context)
            end)

          labels = labels(labelled)
          baseline = RuleSpace.baseline_probability(%{cases: context.cases})
          brier = mean(Enum.zip_with(probabilities, labels, &squared_error/2))
          baseline_brier = mean(Enum.map(labels, &squared_error(baseline, &1)))

          %{
            guard: report.guard,
            brier: brier,
            baseline_brier: baseline_brier,
            improves?: is_number(brier) and is_number(baseline_brier) and brier < baseline_brier
          }
        after
          :ets.delete(context.cache)
        end

      {:error, reason} ->
        %{guard: nil, brier: nil, baseline_brier: nil, improves?: false, refused: reason}
    end
  end

  defp fit_context(tenant, subject_type, cutoff, horizon, split_at) do
    corpus = Induce.corpus(tenant, subject_type, cutoff, horizon)
    discovery = Enum.filter(corpus, &(DateTime.compare(&1.started_at, split_at) == :lt))

    %{
      features: Induce.features(),
      schema: Induce.schema(),
      cases: discovery,
      cache: :ets.new(:forecast_history_backtest, [:set, :public]),
      all_triples: Enum.flat_map(discovery, & &1.triples)
    }
  end

  # --- the report ------------------------------------------------------------

  defp summary(rows) do
    answered = Enum.reject(rows, & &1.abstained?)
    induced_rows = Enum.filter(rows, &is_number(&1.induced.brier))
    covered = answered |> Enum.map(& &1.baseline.covered?) |> Enum.reject(&is_nil/1)

    %{
      cutoffs: length(rows),
      answered: length(answered),
      abstention_rate: rate(length(rows) - length(answered), length(rows)),
      population: rows |> Enum.map(& &1.open) |> Enum.sum(),
      baseline: %{
        brier: mean(Enum.map(answered, & &1.baseline.brier)),
        coverage: mean(Enum.map(covered, &if(&1, do: 1.0, else: 0.0))),
        coverage_measured: length(covered)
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

  # --- loading and arithmetic ------------------------------------------------

  defp load(tenant, subject_type) do
    instances =
      Instance
      |> Ash.Query.filter(subject_type in ^Runner.subject_types(subject_type))
      |> Ash.Query.select([:id, :trigger_depth, :parent_instance_id, :definition_id])
      |> Ash.read!(tenant: tenant, authorize?: false)

    ids = Enum.map(instances, & &1.id)

    events =
      if ids == [] do
        []
      else
        ProcessEvent
        |> Ash.Query.filter(instance_id in ^ids)
        |> Ash.Query.select([:instance_id, :kind, :recorded_at])
        |> Ash.read!(tenant: tenant, authorize?: false)
      end

    %{
      instances: instances,
      definitions: definitions(tenant, instances),
      events: events,
      by_instance: Enum.group_by(events, & &1.instance_id)
    }
  end

  defp definitions(_tenant, []), do: %{}

  defp definitions(tenant, instances) do
    ids = instances |> Enum.map(& &1.definition_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [] do
      %{}
    else
      Definition
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.select([:id, :key])
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> Map.new(&{&1.id, &1.key})
    end
  end

  defp earliest(evs, kinds) do
    evs
    |> Enum.filter(&(&1.kind in List.wrap(kinds)))
    |> Enum.map(& &1.recorded_at)
    |> case do
      [] -> nil
      times -> Enum.min_by(times, &DateTime.to_unix(&1, :microsecond))
    end
  end

  defp labels(labelled) do
    Enum.map(labelled, fn {_instance, _start, outcome} ->
      if outcome == :success, do: 1.0, else: 0.0
    end)
  end

  defp squared_error(nil, _label), do: nil
  defp squared_error(probability, label), do: :math.pow(probability - label, 2)

  defp covered?(_interval, nil), do: nil

  defp covered?(%{"low" => low, "high" => high}, observed_rate) do
    is_number(low) and is_number(high) and observed_rate >= low and observed_rate <= high
  end

  defp covered?(_interval, _observed_rate), do: nil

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
