defmodule AshEnterprise.Induction.MappingOps.Scorer do
  @moduledoc """
  Exact-match cost for one recorded pair: `0` when the candidate's produced
  value equals the recorded target, `1` otherwise. A produced value that
  never equals a target (the evaluator wrote nothing) can never be exact —
  `nil` is not a target value.
  """

  @behaviour AshInduction.Scorer

  @impl true
  def score_case(prediction, {_source, target}, _context),
    do: if(prediction == target, do: 0, else: 1)
end
