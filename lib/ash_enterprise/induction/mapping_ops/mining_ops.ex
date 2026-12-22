defmodule AshEnterprise.Induction.MappingOps.MiningOps do
  @moduledoc """
  The mined prior as a proposer: the operators this tenant's recorded
  solutions used, proposed as a bounded candidate set — a prior, not a
  claim.

  The prior rides the search context (`:mining_prior`), so the proposer
  never reads a table itself; the corpus gate
  (`AshEnterprise.Induction.Mining.load/2`) decides whether this proposer
  runs at all. Every proposed candidate is verified by the IR's evaluator
  like every other candidate: a prior that does not fit costs its own
  evaluation, nothing else.
  """

  @behaviour AshInduction.Proposer

  @impl true
  def name, do: :mining_ops

  @impl true
  def propose(_parents, _cases, context, rng) do
    {Map.get(context, :mining_prior, []), rng}
  end
end
