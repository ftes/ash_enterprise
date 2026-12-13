defmodule AshEnterprise.Forecast.Compare do
  @moduledoc """
  The three-contender table (F3): the recent-history baseline, the induced
  guard model and the statistical challenger, on the same discovery and
  held-out split.

  Per contender (Brier, log loss and abstentions by `AshInduction.Contest`;
  a case a contender abstained on is counted, never averaged in): Brier, log loss, the interval it states for each stratum,
  the case-weighted interval width, coverage (whether each stratum's
  observed held-out rate falls inside that stratum's interval) and the
  number of held-out cases that got no estimate. The baseline is always in
  the table — a comparison that hides it is not one.

  Every interval in the table is a nominal binomial interval; whether any of
  them may carry a percentage is `AshEnterprise.Forecast.Claim`'s decision,
  and this module never prints one.
  """

  alias AshEnterprise.Forecast.{Challenger, Induce, RuleSpace, Runner}
  alias AshInduction.Contest

  @doc """
  Builds the table for one subject type at a cutoff, split by start time.

  Required opts: `:cutoff`, `:split_at`. Optional: `:horizon_days` (7),
  `:minimum_cases` (10), `:seed`.
  """
  @spec table(term(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def table(tenant, subject_type, opts) do
    cutoff = Keyword.fetch!(opts, :cutoff)
    split_at = Keyword.fetch!(opts, :split_at)
    horizon = Keyword.get(opts, :horizon_days, 7)

    with {:ok, induced} <- Induce.search(tenant, subject_type, opts) do
      corpus = Induce.corpus(tenant, subject_type, cutoff, horizon)

      {discovery, held_out} =
        Enum.split_with(corpus, &(DateTime.compare(&1.started_at, split_at) == :lt))

      if discovery == [] or held_out == [] do
        {:error, :empty_split}
      else
        context = %{
          features: Induce.features(),
          schema: Induce.schema(),
          cases: discovery,
          cache: :ets.new(:forecast_compare, [:set, :public]),
          all_triples: Enum.flat_map(discovery, & &1.triples)
        }

        try do
          challenger = Challenger.fit(discovery)
          guard = induced.guard
          overall = RuleSpace.baseline_probability(%{cases: discovery})

          contenders = [
            contender("baseline", held_out, fn _case_item ->
              {overall, :all, interval(counts(discovery))}
            end),
            contender("induced", held_out, fn case_item ->
              {RuleSpace.fitted_probability(guard, case_item, context),
               RuleSpace.stratum(guard, case_item, context),
               RuleSpace.stratum_interval(guard, case_item, context)}
            end),
            contender("challenger", held_out, fn case_item ->
              {probability, key} = Challenger.predict(challenger, case_item)
              {probability, key, interval(Challenger.stratum_counts(challenger, case_item))}
            end),
            contender("persistence", held_out, fn case_item ->
              case prior_case(corpus, case_item, horizon) do
                nil ->
                  {overall, :persistence, nil, true}

                prior ->
                  {label(prior), :persistence, nil, false}
              end
            end)
          ]

          {:ok,
           %{
             guard: guard,
             baseline: "recent_history",
             discovery: length(discovery),
             held_out: length(held_out),
             contenders: contenders
           }}
        after
          :ets.delete(context.cache)
        end
      end
    end
  end

  defp contender(name, held_out, predict) do
    rows =
      Enum.map(held_out, fn case_item ->
        {probability, stratum, interval, abstained?} = prediction(predict.(case_item))

        %{
          case_item: case_item,
          probability: probability,
          stratum: stratum,
          interval: interval,
          abstained?: abstained?
        }
      end)

    # Brier, log loss and the abstention count are `AshInduction.Contest`'s:
    # an abstained case is counted and reported, and does not enter either
    # average - a contender is not scored on a case it declined to answer.
    scored =
      Contest.score(
        name,
        rows,
        fn row -> {row.probability, row.abstained?} end,
        &label(&1.case_item)
      )

    groups = Enum.group_by(rows, & &1.stratum)

    measured =
      groups
      |> Enum.map(fn {_stratum, group} ->
        interval = group |> hd() |> Map.fetch!(:interval)
        observed = group |> Enum.map(&label(&1.case_item)) |> mean()

        %{
          interval: interval,
          observed: observed,
          cases: length(group),
          covered?:
            interval != nil and observed >= elem(interval, 0) and observed <= elem(interval, 1)
        }
      end)
      |> Enum.filter(&(&1.interval != nil))

    %{
      contender: name,
      cases: scored.cases,
      brier: scored.brier,
      log_loss: scored.log_loss,
      coverage:
        if(measured == [], do: nil, else: Enum.count(measured, & &1.covered?) / length(measured)),
      width: weighted_width(measured),
      abstentions: scored.abstentions
    }
  end

  defp prediction({probability, stratum, interval}), do: {probability, stratum, interval, false}

  defp prediction({probability, stratum, interval, abstained?}),
    do: {probability, stratum, interval, abstained?}

  # The most recent case of the same definition whose own window had closed
  # by this case's start: a label that could actually have been known.
  defp prior_case(corpus, case_item, horizon_days) do
    horizon = horizon_days * 86_400

    corpus
    |> Enum.filter(fn prior ->
      definition_key(prior) == definition_key(case_item) and
        DateTime.compare(prior.started_at, case_item.started_at) == :lt and
        DateTime.compare(DateTime.add(prior.started_at, horizon, :second), case_item.started_at) !=
          :gt
    end)
    |> Enum.reduce(nil, fn prior, latest ->
      if latest == nil or DateTime.compare(prior.started_at, latest.started_at) == :gt,
        do: prior,
        else: latest
    end)
  end

  defp definition_key(%{triples: triples}) do
    Enum.find_value(triples, :unknown, fn
      {_subject, :definition_key, value} -> value
      _ -> nil
    end)
  end

  defp weighted_width([]), do: nil

  defp weighted_width(measured) do
    total_cases = Enum.sum(Enum.map(measured, & &1.cases))

    measured
    |> Enum.map(fn %{interval: {low, high}, cases: n} -> (high - low) * n end)
    |> Enum.sum()
    |> Kernel./(total_cases)
  end

  defp interval({_successes, 0}), do: nil
  defp interval({successes, cases}), do: Runner.wilson_interval(successes, cases)

  defp counts(cases) do
    {Enum.count(cases, &(&1.outcome == :success)), length(cases)}
  end

  defp label(%{outcome: :success}), do: 1.0
  defp label(_case_item), do: 0.0

  defp mean([]), do: nil
  defp mean(values), do: Enum.sum(values) / length(values)
end
