defmodule AshEnterprise.Forecast.RuleProposer do
  @moduledoc """
  The closed guard vocabulary (F2): every observed feature value as a single
  `:has` predicate, and every conjunction of two predicates over different
  features. Nothing else — no free expressions, no values nobody recorded,
  no negation for now.

  The vocabulary is derived from the discovery split alone, so a value that
  only appears in the held-out data can never be named by a candidate.
  """

  @behaviour AshInduction.Proposer

  @impl true
  def name, do: :guard_enumerator

  @impl true
  def propose(_parents, cases, context, rng) do
    {guards(cases, context), rng}
  end

  @doc """
  Every guard the closed vocabulary allows over the discovery cases: single
  predicates, then unordered pairs over different features.
  """
  @spec guards([map()], map()) :: [[tuple()]]
  def guards(cases, %{features: features}) do
    values = observed_values(cases)

    singles =
      for name <- Enum.sort(Map.keys(features)),
          value <- Map.get(values, name, []),
          do: [{:has, name, value}]

    pairs =
      for [{:has, a_name, _} = a] <- singles,
          [{:has, b_name, _} = b] <- singles,
          a_name < b_name,
          do: [a, b]

    singles ++ pairs
  end

  defp observed_values(cases) do
    cases
    |> Enum.flat_map(& &1.triples)
    |> Enum.reduce(%{}, fn {_subject, name, value}, acc ->
      Map.update(acc, name, [value], &[value | &1])
    end)
    |> Map.new(fn {name, values} -> {name, values |> Enum.uniq() |> Enum.sort()} end)
  end
end
