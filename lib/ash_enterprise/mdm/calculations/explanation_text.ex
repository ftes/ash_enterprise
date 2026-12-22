defmodule AshEnterprise.Mdm.Calculations.ExplanationText do
  @moduledoc """
  Why a match candidate scored what it did, for the steward's detail: what
  agreed, what did not and what there was nothing to compare, in sentences from
  `AshMdm.Match.Describe.pair/3`.

  The rules are the ones that scored the pair (`rule_set_hash`). A pair scored
  before that was recorded is read by the tenant's active rules of the same
  names. Rule sets are read without authorization: what they say about a pair
  the steward may read is how it was matched, never a value.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshEnterprise.Mdm.{MatchRuleSet, MatchWords}
  alias AshMdm.Match.Describe

  @impl true
  def load(_query, _opts, _context), do: [:explanation, :rule_set_hash]

  @impl true
  def calculate(records, _opts, context) do
    hashes = records |> Enum.map(& &1.rule_set_hash) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    sets =
      MatchRuleSet
      |> Ash.Query.filter(content_hash in ^hashes or status == :active)
      |> Ash.Query.select([:content_hash, :rules])
      |> Ash.read!(tenant: context.tenant, authorize?: false)

    words = [labels: MatchWords.labels(), translate: &MatchWords.translate/3]
    {:ok, Enum.map(records, &text(&1, sets, words))}
  end

  # The importer's own question, which no rule scored.
  defp text(%{explanation: %{"rules" => [%{"rule" => "email_collision"} | _]}}, _sets, _words),
    do: dgettext("match_rules", "The email already belongs to another person.")

  defp text(%{explanation: %{} = explanation} = pair, sets, words)
       when map_size(explanation) > 0 do
    pair |> rules(sets) |> Describe.pair(explanation, words) |> Describe.text()
  end

  defp text(_pair, _sets, _words), do: nil

  defp rules(%{rule_set_hash: hash, explanation: explanation}, sets) do
    names = explanation |> Map.keys() |> Enum.sort()

    scored_by =
      Enum.find(sets, &(hash && &1.content_hash == hash)) ||
        Enum.find(sets, &(Enum.sort(Enum.map(&1.rules, fn rule -> rule["name"] end)) == names))

    if scored_by, do: scored_by.rules, else: []
  end
end
