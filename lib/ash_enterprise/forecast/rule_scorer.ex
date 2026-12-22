defmodule AshEnterprise.Forecast.RuleScorer do
  @moduledoc """
  Brier cost for one case under the induction seam (F2): the squared error
  between the guard's leave-one-out probability and whether the case reached
  its horizon's success. `0.0` is a perfect probability, not a perfect
  selection — the search ranks guards, it does not certify one.
  """

  @behaviour AshInduction.Scorer

  @impl true
  def score_case(probability, case_item, _context) do
    :math.pow(probability - label(case_item), 2)
  end

  @doc "1.0 for a success, 0.0 otherwise — the label a probability is scored against."
  @spec label(map()) :: float()
  def label(%{outcome: :success}), do: 1.0
  def label(_case_item), do: 0.0
end
