defmodule AshEnterprise.Forecast.Induce do
  @moduledoc """
  F2: does a three-valued guard over start-time features buy anything the
  recent-history baseline does not?

  `search/3` asks about cases that have just started: the corpus is the
  closed-window history at a cutoff, split by start time into a discovery set and
  a later held-out set. The kernel searches the closed guard vocabulary
  (`RuleProposer`) over the discovery cases with the Brier scorer, and the
  winner's fitted stratum rates are measured on the held-out cases that the
  search never saw — beside the baseline, always.

  `discover/2` is the search alone, over whatever comparable cases it is given.
  The history backtest uses it at the age of the cases open at a cutoff.

  Nothing is written. The report is a ranking and two numbers; a guard that
  is worth a proposal is the sleep pass's question, not this module's.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.Definition
  alias AshEnterprise.Forecast.{Cases, RuleProposer, RuleScorer, RuleSpace}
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
  The corpus at a cutoff for a case that has just started: every live case whose
  window from its start had closed by then, with its start-time feature triples. The issued runner's history and this corpus
  share one rule for what a case is and how it ended
  (`AshEnterprise.Forecast.Cases`). The features are those of the instance the
  case started as, whatever superseded it later.
  """
  @spec corpus(term(), String.t(), DateTime.t(), pos_integer()) :: [map()]
  def corpus(tenant, subject_type, cutoff, horizon_days \\ 7) do
    known = Cases.known_at(subject_type, tenant, cutoff)
    definitions = definition_keys(tenant, Enum.map(known, & &1.first))

    known |> Cases.comparable(0, horizon_days, cutoff) |> examples(definitions)
  end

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

    cases = corpus(tenant, subject_type, cutoff, horizon_days)

    {discovery, held_out} =
      Enum.split_with(cases, &(DateTime.compare(&1.started_at, split_at) == :lt))

    cond do
      length(discovery) < minimum ->
        {:error, {:insufficient_discovery, length(discovery)}}

      held_out == [] ->
        {:error, :empty_holdout}

      true ->
        with_context(discovery, &measure(&1, held_out, opts))
    end
  end

  defp measure(%{cases: discovery} = context, held_out, opts) do
    %{winner: winner, root: root, result: result} = discover(context, opts)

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
       held_out:
         held_out_report(
           winner.candidate,
           RuleSpace.baseline_probability(context),
           held_out,
           context
         ),
       search: %{
         evaluations: result.evaluations,
         pruned: result.pruned,
         generations: result.generations_run,
         stop_reason: result.stop_reason
       }
     }}
  end

  @doc """
  Searches the guard vocabulary over a context's cases (`with_context/2`). The
  winner is the root, the baseline itself, unless a guard scores better.
  """
  @spec discover(map(), keyword()) :: %{winner: map(), root: map() | nil, result: map()}
  def discover(%{cases: discovery} = context, opts \\ []) do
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

    %{winner: winner, root: root, result: result}
  end

  @doc "Runs `fun` with the context the guards are fitted in over these cases."
  @spec with_context([map()], (map() -> result)) :: result when result: term()
  def with_context(cases, fun) do
    cache = :ets.new(:forecast_rule_counts, [:set, :public])

    try do
      fun.(%{
        features: @features,
        schema: @schema,
        cases: cases,
        cache: cache,
        all_triples: Enum.flat_map(cases, & &1.triples)
      })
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

  @doc """
  Comparable cases (`Cases.comparable/4`) as the guards read them. A case whose
  outcome is unknown is left out: it is neither a success nor a failure.
  """
  @spec examples([{Cases.t(), Cases.standing()}], %{Ecto.UUID.t() => String.t()}) :: [map()]
  def examples(comparable, definitions) do
    for {case_item, outcome} <- comparable,
        outcome != :unknown,
        do: describe(case_item, outcome, definitions)
  end

  @doc "The process key of each definition these instances run, by definition id."
  @spec definition_keys(term(), [map()]) :: %{Ecto.UUID.t() => String.t()}
  def definition_keys(tenant, instances) do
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

  @doc """
  A case as the guards read it: its outcome, and the features knowable at its own
  start. The history backtest describes an open subject with this too, so it and
  a settled case share one vocabulary.
  """
  @spec describe(Cases.t(), Cases.standing(), %{Ecto.UUID.t() => String.t()}) :: map()
  def describe(%{id: id, first: first, started_at: started_at}, outcome, definitions) do
    key = Map.get(definitions, first.definition_id)

    triples =
      [
        {id, :trigger_depth, first.trigger_depth},
        {id, :has_parent, first.parent_instance_id != nil}
      ] ++ if(key, do: [{id, :definition_key, key}], else: [])

    %{
      subject_id: id,
      started_at: started_at,
      outcome: if(outcome == :completed, do: :success, else: :failure),
      triples: triples
    }
  end
end
