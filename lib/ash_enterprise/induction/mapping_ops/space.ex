defmodule AshEnterprise.Induction.MappingOps.Space do
  @moduledoc """
  The candidate space for one target field's mapping operator: a candidate
  is one closed-vocabulary operator with its closed argument grid, evaluated
  through `AshMdm.Mapping.Evaluator.run/3` — the IR's own evaluator is the
  sandbox, so a ranked candidate is by construction something the evaluator
  would run unchanged in a mapping.
  """

  @behaviour AshInduction.Space

  alias AshMdm.Mapping.Evaluator

  @impl true
  def root(_context), do: {"identity", %{}}

  @impl true
  def canonical_key({op, args} = _candidate), do: {op, args}

  @impl true
  def valid?(candidate, context), do: candidate in Map.fetch!(context, :op_grid)

  @impl true
  def evaluate(candidate, {source, _target}, _context) do
    rule = rule(candidate)

    # A rule the evaluator refuses on this value (unparseable, wrong type)
    # writes nothing: the pair is a miss, not a crash — the operator stays in
    # the ranking and shows exactly where it fails.
    case Evaluator.run([rule], %{"v" => source}) do
      {:ok, %{"out" => value}} -> {:ok, value}
      {:ok, _produced_nothing} -> {:ok, nil}
      {:error, {:rule, _rule, _reason}} -> {:ok, nil}
    end
  end

  @impl true
  def complexity({_op, _args}, _context), do: 0.0

  @doc "The mapping rule map for a candidate, ready for a person to file."
  @spec rule({String.t(), map()}) :: map()
  def rule({op, args}),
    do: %{"op" => op, "args" => args, "path" => "v", "target" => "out"}
end
