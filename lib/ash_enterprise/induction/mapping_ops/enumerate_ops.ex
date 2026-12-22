defmodule AshEnterprise.Induction.MappingOps.EnumerateOps do
  @moduledoc """
  The proposer for the argument-closed operator grid: one generation
  enumerates every operator/argument pair the grid allows. The grid is the
  whole search — bounded, closed, and exhaustive — so ranking is exact and
  the out-of-model share is earned, not argued.
  """

  @behaviour AshInduction.Proposer

  @impl true
  def name, do: :enumerate_ops

  @impl true
  def propose(_parents, _cases, context, rng) do
    {Map.fetch!(context, :op_grid), rng}
  end
end
