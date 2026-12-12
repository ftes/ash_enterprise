defmodule AshEnterprise.Forecast.Induce do
  @moduledoc """
  F2: does a three-valued guard over start-time features buy anything the
  recent-history baseline does not?

  The corpus is the closed-window history at a cutoff, split by start time
  into a discovery set and a later held-out set. The kernel searches the
  closed guard vocabulary (`RuleProposer`) over the discovery cases with the
  Brier scorer, and the winner's fitted stratum rates are measured on the
  held-out cases that the search never saw — beside the baseline, always.

  Nothing is written. The report is a ranking and two numbers; a guard that
  is worth a proposal is the sleep pass's question, not this module's.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{RuleProposer, RuleScorer, RuleSpace, Runner}
  alias AshRules.Ir.FactSchema

  @features %{trigger_depth: :integer, has_parent: :boolean, definition_key: :string}

  @schema FactSchema.new([
            AshRules.Ir.Fact.new(:trigger_depth, :integer, missing: :unknown),
            AshRules.Ir.Fact.new(:has_parent, :boolean, missing: :unknown),
            AshRules.Ir.Fact.new(:definition_key, :string, missing: :unknown)
          ])

  @doc "The closed feature vocabulary the guards may name."
  @spec features() :: %{atom() => atom()}
  def features, do: @features

  @doc "The fact schema the guards are evaluated against."
  @spec schema() :: AshRules.Ir.FactSchema.t()
  def schema, do: @schema

  @doc """
  The corpus at a cutoff: one case per instance whose outcome was knowable
  then, with its start-time feature triples. The issued runner's history and
  this corpus share one outcome rule (`Runner.outcome/5`).
  """
  @spec corpus(term(), String.t(), DateTime.t(), pos_integer()) :: [map()]
  def corpus(tenant, subject_type, cutoff, horizon_days \\ 7),
    do: cases(tenant, subject_type, cutoff, horizon_days)

  @doc """
  Searches the guard vocabulary over the discovery split and measures the
  winner against the baseline on the held-out split.

  Required opts: `:cutoff`, `:split_at`. Optional: `:horizon_days` (7),
  `:minimum_cases` (10), `:seed` (0).
  """
  @spec search(term(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def search(tenant, subject_type, opts) do
    cutoff = Keyword.fetch!(opts, :cutoff)
    split_at = Keyword.fetch!(opts, :split_at)
    horizon_days = Keyword.get(opts, :horizon_days, 7)
    minimum = Keyword.get(opts, :minimum_cases, 10)

    cases = cases(tenant, subject_type, cutoff, horizon_days)

    {discovery, held_out} =
      Enum.split_with(cases, &(DateTime.compare(&1.started_at, split_at) == :lt))

    cond do
      length(discovery) < minimum ->
        {:error, {:insufficient_discovery, length(discovery)}}

      held_out == [] ->
        {:error, :empty_holdout}

      true ->
        run(discovery, held_out, opts)
    end
  end

  defp run(discovery, held_out, opts) do
    cache = :ets.new(:forecast_rule_counts, [:set, :public])

    context = %{
      features: @features,
      schema: @schema,
      cases: discovery,
      cache: cache,
      all_triples: Enum.flat_map(discovery, & &1.triples)
    }

    try do
      {:ok, result} =
        AshInduction.search(RuleSpace, [RuleProposer], RuleScorer, discovery,
          context: context,
          max_generations: 1,
          early_stop_rounds: 0,
          top_k_total: 5,
          proposer_cap: 500,
          seed: Keyword.get(opts, :seed, 0)
        )

      root = Enum.find(result.candidates, &(&1.proposer == :root))

      winner =
        result.candidates
        |> Enum.reject(&(&1.proposer == :root))
        |> Enum.find(fn candidate ->
          root == nil or candidate.total_score < root.total_score - 1.0e-12
        end)
        |> Kernel.||(root)

      baseline = RuleSpace.baseline_probability(context)

      {:ok,
       %{
         guard: winner.candidate,
         baseline: "recent_history",
         discovery: %{
           cases: length(discovery),
           brier_baseline: mean_error(root, length(discovery)),
           brier_induced: mean_error(winner, length(discovery)),
           candidates: top_candidates(result, 3)
         },
         held_out: held_out_report(winner.candidate, baseline, held_out, context),
         search: %{
           evaluations: result.evaluations,
           pruned: result.pruned,
           generations: result.generations_run,
           stop_reason: result.stop_reason
         }
       }}
    after
      :ets.delete(cache)
    end
  end

  defp held_out_report(guard, baseline, held_out, context) do
    pairs =
      Enum.map(held_out, fn case_item ->
        induced = RuleSpace.fitted_probability(guard, case_item, context)
        {baseline, induced, RuleScorer.label(case_item)}
      end)

    brier_baseline = mean(Enum.map(pairs, fn {b, _i, y} -> :math.pow(b - y, 2) end))
    brier_induced = mean(Enum.map(pairs, fn {_b, i, y} -> :math.pow(i - y, 2) end))

    %{
      cases: length(held_out),
      brier_baseline: brier_baseline,
      brier_induced: brier_induced,
      improves?:
        is_number(brier_induced) and is_number(brier_baseline) and
          brier_induced < brier_baseline
    }
  end

  defp top_candidates(result, k) do
    result.candidates
    |> Enum.take(k)
    |> Enum.map(fn candidate ->
      %{
        guard: candidate.candidate,
        total_score: candidate.total_score,
        proposer: candidate.proposer
      }
    end)
  end

  defp mean_error(nil, _n), do: nil
  defp mean_error(candidate, n) when n > 0, do: candidate.error_score / n
  defp mean_error(_candidate, _n), do: nil

  defp mean([]), do: nil
  defp mean(values), do: Enum.sum(values) / length(values)

  # --- the corpus ------------------------------------------------------------

  defp cases(tenant, subject_type, cutoff, horizon_days) do
    instances =
      Instance
      |> Ash.Query.filter(subject_type in ^Runner.subject_types(subject_type))
      |> Ash.Query.select([:id, :trigger_depth, :parent_instance_id, :definition_id])
      |> Ash.read!(tenant: tenant, authorize?: false)

    ids = Enum.map(instances, & &1.id)
    definitions = definitions(tenant, instances)

    events =
      if ids == [] do
        []
      else
        ProcessEvent
        |> Ash.Query.filter(instance_id in ^ids and recorded_at <= ^cutoff)
        |> Ash.Query.select([:instance_id, :kind, :recorded_at])
        |> Ash.read!(tenant: tenant, authorize?: false)
      end

    by_instance = Enum.group_by(events, & &1.instance_id)

    for instance <- instances,
        case_item =
          case_for(
            instance,
            Map.get(by_instance, instance.id, []),
            definitions,
            cutoff,
            horizon_days
          ),
        case_item != nil,
        do: case_item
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

  defp case_for(instance, evs, definitions, cutoff, horizon_days) do
    start = earliest(evs, :instance_started)
    terminal = earliest(evs, Runner.terminal_kinds())
    completed = earliest(evs, :instance_completed)

    if start == nil do
      nil
    else
      case Runner.outcome(start, terminal, completed, horizon_days, cutoff) do
        :pending -> nil
        outcome -> build_case(instance, start, outcome, definitions)
      end
    end
  end

  @doc """
  The feature triples for one instance: everything knowable about it at its
  own start. The history backtest hands the same triples to the model the
  seam fits, so an open subject and a closed-window case are described by one
  vocabulary.
  """
  @spec triples(map(), term()) :: [{term(), atom(), term()}]
  def triples(instance, definition_key) do
    [
      {instance.id, :trigger_depth, instance.trigger_depth},
      {instance.id, :has_parent, instance.parent_instance_id != nil}
    ] ++ if(definition_key, do: [{instance.id, :definition_key, definition_key}], else: [])
  end

  defp build_case(instance, start, outcome, definitions) do
    %{
      subject_id: instance.id,
      started_at: start,
      outcome: outcome,
      triples: triples(instance, Map.get(definitions, instance.definition_id))
    }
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
end
