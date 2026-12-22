defmodule AshEnterprise.Mdm.Calculations.ChangedPairsText do
  @moduledoc """
  The pairs a match-rule proposal would move, one line each, grouped by what
  would happen to them. Reads only the proposal's own stored replay, which holds
  ids and outcomes: never a record's values.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  @impl true
  def load(_query, _opts, _context), do: [:changed_pairs]

  @impl true
  def calculate(records, _opts, _context),
    do: {:ok, Enum.map(records, &text(&1.changed_pairs || []))}

  defp text([]), do: dgettext("match_rules", "No decided pair would move.")

  defp text(pairs) do
    pairs
    |> Enum.sort_by(&{not &1["flip"], &1["after"], &1["candidate_id"]})
    |> Enum.map_join("\n", fn pair ->
      dgettext("match_rules", "%{pair}: %{verdict}. Today %{before}, then %{after}.%{flip}",
        pair: pair["candidate_id"],
        verdict: verdict(pair["verdict"]),
        before: band(pair["before"]),
        after: band(pair["after"]),
        flip: if(pair["flip"], do: " " <> against(), else: "")
      )
    end)
  end

  defp against, do: dgettext("match_rules", "This would undo a steward's decision.")

  defp verdict("match"), do: dgettext("match_rules", "a steward confirmed it")
  defp verdict("non_match"), do: dgettext("match_rules", "people keep these records apart")

  defp band("admit"), do: dgettext("match_rules", "it merges on its own")
  defp band("review"), do: dgettext("match_rules", "a steward decides")
  defp band("omit"), do: dgettext("match_rules", "it is not a match")
end
