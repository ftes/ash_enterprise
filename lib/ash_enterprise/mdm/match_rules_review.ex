defmodule AshEnterprise.Mdm.MatchRulesReview do
  @moduledoc """
  The `"match_rules"` space of the induction review reads
  (`AshEnterprise.Induction.ReviewSpace`): the walk the match-rule search left
  (`AshEnterprise.Mdm.MatchLearning.walk/5`), its pairs, and what each candidate
  rule set would do with one.

  ## The cases

  The pairs of the rule set the walk started from, on the tune side of the
  verdict split (`AshEnterprise.Mdm.MatchLearning.split_options/0`), as the
  learning reads them:

    * a pair a steward decided, or a merge somebody undid, is `:settled`,
      recorded as `"match"` or `"no_match"`;
    * a pair waiting for a steward in the review band is `:open`, with nothing
      recorded. These are the ones "which pair teaches the most"
      (`AshEnterprise.Induction.NextEvidence`) picks from.

  A held-out pair is never a case, decided or waiting: a person who decided a
  pair because a review pointed at it would make the held-out measure a chosen
  sample. A pair drawn for a random check (`audit_of`) is not a case while it
  waits either: its steward must not see what the rules make of it.

  ## The answers

  A candidate's answer is the band its rules give the pair, by rescoring what
  was recorded of it (`AshMdm.Learning.Replay`) through the tenant's band table:
  `"match"` for admit, `"no_match"` for omit. A pair it would send to a steward
  has no answer (nil): the candidate leaves it to a person, which is neither
  right nor wrong. A pair it cannot be rescored on is an error, and the review
  reads count it as no answer.

  A candidate's key is `AshMdm.Learning.change_key/2` from the rules the walk
  started from, the key its proposal is filed and declined under.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshEnterprise.Mdm.{MatchCandidate, MatchLearning}
  alias AshMdm.Learning
  alias AshMdm.Learning.Replay
  alias AshMdm.Tuning.Split

  @doc "The rules a kept walk started from, as `AshMdm.Learning` reads a rule set."
  @spec base(map()) :: %{rules: [map()], combine: String.t()}
  def base(%{"base" => %{"rules" => rules, "combine" => combine}}) when is_list(rules),
    do: %{rules: rules, combine: combine}

  @doc "A candidate's key: what it changes about the rules the walk started from."
  @spec key(map(), [map()]) :: String.t()
  def key(state, rules), do: Learning.change_key(base(state), rules)

  @doc "A candidate in a few words."
  @spec label([map()]) :: String.t()
  def label(rules), do: dgettext("match_rules", "Rules: %{count}", count: length(rules))

  @doc "The pairs of the walk kept as `state`, in `tenant`. See the module doc."
  @spec cases(map(), Ash.UUID.t()) :: [map()]
  def cases(%{"base" => base} = state, tenant) do
    golden_resource = base["golden_resource"]
    split = MatchLearning.split_options()

    case MatchLearning.band(golden_resource, tenant) do
      {:ok, %{band: band}} ->
        row = %{set: base(state), band: band}

        settled =
          for pair <- MatchLearning.verdicts(golden_resource, base["scope"] || "", tenant),
              Map.get(pair, :measure?, true) == false or Split.side(pair.id, split) == :tune,
              do: settled(pair, row)

        open =
          for pair <- waiting(golden_resource, tenant),
              Split.side(pair.id, split) == :tune,
              do: open(pair, row)

        Enum.sort_by(settled ++ open, & &1.ref)

      # No band table: no candidate can answer, so there is nothing to review.
      {:error, _reason} ->
        []
    end
  end

  defp settled(pair, row) do
    %{
      ref: pair.id,
      label: pair_label(pair.id),
      text:
        if(pair.measure? == false,
          do: dgettext("match_rules", "A merge somebody undid"),
          else: dgettext("match_rules", "Decided by a steward")
        ),
      recorded: if(pair.verdict == :match, do: "match", else: "no_match"),
      status: :settled,
      digest: digest([pair.id, to_string(pair.verdict), pair[:rule_set_hash]]),
      recorded_run: nil,
      row: Map.put(row, :pair, pair)
    }
  end

  defp open(pair, row) do
    %{
      ref: pair.id,
      label: pair_label(pair.id),
      text: dgettext("match_rules", "Waiting for a steward"),
      recorded: nil,
      status: :open,
      digest: digest([pair.id, "waiting", pair[:rule_set_hash]]),
      recorded_run: nil,
      row: Map.put(row, :pair, pair)
    }
  end

  # Pairs waiting in the review band that the rule set's versions scored, read
  # as the machine, like the learning's verdicts. Only ids, outcomes and
  # scores leave here.
  defp waiting(golden_resource, tenant) do
    scored_by = MatchLearning.scored_by(golden_resource, tenant)

    candidates =
      MatchCandidate
      |> Ash.Query.filter(
        golden_resource == ^golden_resource and status == :pending and band == :review and
          is_nil(audit_of)
      )
      |> Ash.Query.select([:id, :explanation, :comparisons, :rule_set_hash])
      |> Ash.Query.sort(id: :asc)
      |> Ash.read!(tenant: tenant, authorize?: false)

    for candidate <- candidates, {:ok, rules} <- [scored_by.(candidate)] do
      %{
        id: candidate.id,
        explanation: candidate.explanation,
        comparisons: candidate.comparisons,
        rule_set_hash: candidate.rule_set_hash,
        scored_by: rules
      }
    end
  end

  @doc "What `rules` make of a case's pair. See the module doc."
  @spec answer(map(), [map()]) :: {:ok, String.t() | nil} | {:error, term()}
  def answer(%{pair: pair, set: set, band: band}, rules) when is_list(rules) do
    case Replay.judge(%{set | rules: rules}, pair, band) do
      {:ok, {:admit, _score}} -> {:ok, "match"}
      {:ok, {:omit, _score}} -> {:ok, "no_match"}
      {:ok, {:review, _score}} -> {:ok, nil}
      {:error, reason} -> {:error, reason}
    end
  end

  defp pair_label(id), do: dgettext("match_rules", "Pair %{ref}", ref: String.slice(id, 0, 8))

  defp digest(parts) do
    "sha256:" <>
      Base.encode16(:crypto.hash(:sha256, Enum.map_join(parts, "\n", &to_string/1)),
        case: :lower
      )
  end
end
