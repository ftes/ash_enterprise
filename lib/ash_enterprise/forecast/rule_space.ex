defmodule AshEnterprise.Forecast.RuleSpace do
  @moduledoc """
  The induction seam of the forecasting programme (F2): a candidate is a
  guard of three-valued `ash_rules` predicates over features knowable at a
  case's start, and the estimator is the stratified recent-history rate with
  Laplace smoothing, falling back to the overall rate when a stratum is too
  thin to speak.

  Guards are the platform's own IR: a `:has` predicate per feature value, a
  conjunction when the candidate names more than one, evaluated by
  `AshRules.Evaluator.Set` against a fact schema that declares every feature
  `missing: :unknown`. A subject whose feature was never recorded is
  `unknown` for that predicate — it does not hold — and falls to the
  fallback, which is the doctrine rather than a convenience.

  Probabilities are leave-one-out: a case's own outcome never informs its
  own prediction, so a guard cannot look prescient by containing the case
  it is scoring. The cache in the context only memoises a pure count per
  candidate; deletion order does not change a number.
  """

  @behaviour AshInduction.Space

  alias AshEnterprise.Forecast.RuleScorer
  alias AshRules.Evaluator.Set
  alias AshRules.Ir.{Predicate, Var}

  @alpha 1.0

  @impl true
  def root(_context), do: []

  @impl true
  def canonical_key(guard), do: guard

  @impl true
  def valid?(guard, %{features: features}) when is_list(guard) do
    case guard do
      [] -> true
      predicates -> Enum.all?(predicates, &valid_predicate?(&1, features))
    end
  end

  def valid?(_guard, _context), do: false

  defp valid_predicate?({:has, name, _value}, features), do: Map.has_key?(features, name)
  defp valid_predicate?(_other, _features), do: false

  @impl true
  def evaluate(guard, case_item, context) do
    {:ok, probability(guard, case_item, context)}
  end

  @impl true
  def complexity(guard, _context), do: length(guard) * 1.0e-9

  @doc """
  The probability a guard assigns to one case, leave-one-out: membership
  under the guard, a smoothed stratum rate fitted on the other discovery
  cases, and the overall smoothed rate as the fallback.
  """
  @spec probability([tuple()], map(), map()) :: float()
  def probability(guard, case_item, context) do
    counts = counts(guard, context)
    y = RuleScorer.label(case_item)
    overall = smoothed(counts.total_s, counts.total_n) || 0.5

    if holds_under?(guard, case_item, context, counts) do
      smoothed(counts.holds_s - y, counts.holds_n - 1) || overall
    else
      smoothed(counts.total_s - counts.holds_s - y, counts.total_n - counts.holds_n - 1) ||
        overall
    end
  end

  @doc "The fitted (non-leave-one-out) probability for a case outside the discovery set."
  @spec fitted_probability([tuple()], map(), map()) :: float()
  def fitted_probability(guard, case_item, context) do
    counts = counts(guard, context)
    overall = smoothed(counts.total_s, counts.total_n) || 0.5

    # A held-out case was never in the discovery set, so its membership is
    # evaluated on its own facts; the counts stay the discovery split's.
    if holds_case?(guard, case_item, context.schema) do
      smoothed(counts.holds_s, counts.holds_n) || overall
    else
      smoothed(counts.total_s - counts.holds_s, counts.total_n - counts.holds_n) || overall
    end
  end

  defp holds_case?([], _case_item, _schema), do: true

  defp holds_case?(guard, %{triples: triples, subject_id: subject_id}, schema) do
    {:ok, plan} = Set.compile(schema, to_predicates(guard))
    {:ok, membership} = Set.membership(plan, triples, [])

    membership
    |> Map.fetch!(:in)
    |> MapSet.new()
    |> MapSet.member?(subject_id)
  end

  @doc """
  The overall discovery rate, smoothed — the recent-history baseline the
  report always names.
  """
  @spec baseline_probability(map()) :: float()
  def baseline_probability(context) do
    counts = counts([], context)
    smoothed(counts.total_s, counts.total_n) || 0.5
  end

  defp smoothed(_s, n) when n <= 0, do: nil
  defp smoothed(s, n), do: (s + @alpha) / (n + 2 * @alpha)

  defp holds_under?([], _case_item, _context, _counts), do: true

  defp holds_under?(_guard, case_item, _context, %{holds: holds}),
    do: MapSet.member?(holds, case_item.subject_id)

  @doc """
  The stratum a case falls in under a guard: `:holds` or `:other`. A case
  outside the discovery set is evaluated on its own facts.
  """
  @spec stratum([tuple()], map(), map()) :: :holds | :other
  def stratum([], _case_item, _context), do: :other

  def stratum(guard, case_item, context) do
    if holds_case?(guard, case_item, context.schema), do: :holds, else: :other
  end

  @doc """
  The Wilson interval for the stratum a case falls in, or `nil` when that
  stratum has no discovery cases to speak from.
  """
  @spec stratum_interval([tuple()], map(), map()) :: {float(), float()} | nil
  def stratum_interval(guard, case_item, context) do
    counts = counts(guard, context)

    {successes, cases} =
      if holds_case?(guard, case_item, context.schema) do
        {counts.holds_s, counts.holds_n}
      else
        {counts.total_s - counts.holds_s, counts.total_n - counts.holds_n}
      end

    if cases > 0,
      do: AshEnterprise.Forecast.Runner.wilson_interval(trunc(successes), cases),
      else: nil
  end

  # --- counts, memoised per candidate --------------------------------------

  defp counts([], %{cases: cases}) do
    holds = MapSet.new(cases, & &1.subject_id)
    total_s = Enum.reduce(cases, 0.0, fn case_item, acc -> acc + RuleScorer.label(case_item) end)

    %{
      holds: holds,
      holds_n: length(cases),
      holds_s: total_s,
      total_n: length(cases),
      total_s: total_s
    }
  end

  defp counts(guard, %{cache: cache} = context) do
    case :ets.lookup(cache, guard) do
      [{^guard, counts}] ->
        counts

      [] ->
        counts = compute_counts(guard, context)
        :ets.insert(cache, {guard, counts})
        counts
    end
  end

  defp compute_counts(guard, %{cases: cases, schema: schema, all_triples: triples}) do
    {:ok, plan} = Set.compile(schema, to_predicates(guard))
    {:ok, membership} = Set.membership(plan, triples, [])
    holds = membership |> Map.fetch!(:in) |> MapSet.new()

    {holds_n, holds_s} =
      Enum.reduce(cases, {0, 0.0}, fn case_item, {n, s} ->
        if MapSet.member?(holds, case_item.subject_id),
          do: {n + 1, s + RuleScorer.label(case_item)},
          else: {n, s}
      end)

    total_s = Enum.reduce(cases, 0.0, fn case_item, acc -> acc + RuleScorer.label(case_item) end)

    %{holds: holds, holds_n: holds_n, holds_s: holds_s, total_n: length(cases), total_s: total_s}
  end

  @doc false
  def to_predicates(guard) do
    Enum.map(guard, fn {:has, name, value} ->
      %Predicate{op: :has, subject: %Var{name: :subject}, name: name, value: value}
    end)
  end
end
