defmodule AshEnterprise.Forecast.Challenger do
  @moduledoc """
  A deliberately simple statistical challenger (F3): a Laplace-smoothed
  success rate per definition, falling back to the overall rate.

  Its only job is to answer "does symbolic complexity buy anything?" — it
  has no guard, no search and no vocabulary. It is fitted on the discovery
  split like every contender, and it is reported beside the baseline and
  the induced model whether or not it wins.
  """

  @alpha 1.0

  @doc """
  Fits the challenger on discovery cases: the overall rate, the rate per
  definition key, and the raw counts each interval is derived from.
  """
  @spec fit([map()]) :: map()
  def fit(cases) do
    by_key = Enum.group_by(cases, &definition_key/1)

    %{
      overall: smoothed(cases),
      overall_counts: counts(cases),
      by_key: Map.new(by_key, fn {key, group} -> {key, smoothed(group)} end),
      counts: Map.new(by_key, fn {key, group} -> {key, counts(group)} end)
    }
  end

  @doc "The challenger's probability for a case, and the stratum it read."
  @spec predict(map(), map()) :: {float(), term()}
  def predict(%{by_key: by_key, overall: overall}, case_item) do
    key = definition_key(case_item)
    {Map.get(by_key, key, overall), key}
  end

  @doc "The raw `{successes, cases}` behind a case's stratum."
  @spec stratum_counts(map(), map()) :: {non_neg_integer(), non_neg_integer()}
  def stratum_counts(%{counts: counts, overall_counts: overall_counts}, case_item) do
    Map.get(counts, definition_key(case_item), overall_counts)
  end

  @doc "The definition key a case was started under, or `:other` when none was recorded."
  @spec definition_key(map()) :: term()
  def definition_key(%{triples: triples}) do
    Enum.find_value(triples, :other, fn
      {_subject, :definition_key, value} -> value
      _other -> nil
    end)
  end

  defp counts(cases) do
    successes = Enum.count(cases, &(&1.outcome == :success))
    {successes, length(cases)}
  end

  defp smoothed([]), do: 0.5

  defp smoothed(cases),
    do: (Enum.count(cases, &(&1.outcome == :success)) + @alpha) / (length(cases) + 2 * @alpha)
end
