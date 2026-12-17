defmodule AshEnterprise.Mdm.MatchLearning do
  @moduledoc """
  What `AshMdm.Learning` needs to know of this host to propose better match
  rules (ADR 0047, ADR 0054): which pairs people decided, and how the tenant's
  band table reads a score. `AshEnterprise.Mdm.MatchRuleProposal` names it as
  its source. Nothing here changes matching.

  ## What counts as a decision

  | What happened | Counts as | Measured on |
  |---|---|---|
  | A steward confirmed the pair | a match | yes |
  | A steward rejected it | not a match | yes |
  | Two people were merged, by a steward or by the admit band, and a person has since undone it (`Person.mdm_unmerge`) | not a match | no |

  An undone merge teaches, but it is here because something was wrong once, so
  measuring on it would make every version of the rules look worse than it is.
  It overrides the steward's earlier confirm. A merge of an import row into a
  person has no undo, so it never reads as one. A pair the admit band merged
  and nobody undid says nothing: no person looked at it.

  ## Which rules a pair is about

  Two rule sets score people: the import's and the people sweep's
  (`AshEnterprise.Mdm.People.rule_set_key/0`), and a candidate names only its
  golden resource. So a pair belongs to the rule set its `rule_set_hash` names.
  A pair scored before that was recorded belongs to a set whose rules have
  exactly the names its explanation has, and to none otherwise.

  ## The split

  The seed is this host's, not `ash_mdm`'s default. A pair keeps the side it had
  in every earlier proposal, so no proposal learns from a pair an earlier one
  was measured on.

  ## The walk

  The search that invents rules is kept as a walk of the `"match_rules"` review
  space (`walk/5`, `AshEnterprise.Mdm.MatchRulesReview`), one per rule set and
  set of verdicts, so the review reads can say which waiting pair a steward
  should decide next. It holds the best 100 candidates and the rules it started
  from (among the candidates, as the baseline), never a value and never a
  held-out pair. Only the finished walk is kept: it is read, never resumed, so the
  generations before it are not saved. Keeping it is advice: a walk that cannot
  be kept is logged and leaves the proposal as it is.
  """

  @behaviour AshMdm.Learning.Source

  require Ash.Query
  require Logger

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Induction.Research
  alias AshEnterprise.Mdm.{Banding, MatchCandidate, MatchRuleSet}

  @split [
    seed: "ash_enterprise.mdm.verdict_split.v1",
    held_out_percent: 30,
    minimum_held_out: 10
  ]

  # The fields a later rule may be learned over. The people source also maps the
  # observation's own ids; two records of one person never share those.
  @compared ~w(name email email_domain co_occurrence)

  @doc """
  The split of the verdicts (`AshMdm.Tuning.Split`): its seed, the share held out
  (30 percent) and the fewest held-out verdicts that count as evidence (10).
  """
  @spec split_options() :: keyword()
  def split_options, do: @split

  @doc """
  Scores a pair, as the attributes its candidate stores: the score and its
  explanation, which rules gave it, and how each field compared, so a later
  version of the rules can be replayed on it. Outcomes only, never a value.
  """
  @spec judge(MatchRuleSet.t(), map(), map()) :: map()
  def judge(rule_set, staged, golden) do
    unread = Enum.uniq(Map.keys(staged) ++ Map.keys(golden)) -- @compared
    AshMdm.Match.judge(rule_set, staged, golden, similar: ["name"], except: unread)
  end

  @impl true
  def options(_golden_resource), do: [split: @split]

  @impl true
  def band(_golden_resource, tenant) do
    with {:ok, table} <- Banding.definition(tenant) do
      score = fn score, _explanation, _pair -> score end
      {:ok, %{id: table.id, band: {score, &Banding.preview(&1, tenant, pinned: table.id)}}}
    end
  end

  @kept 100

  @doc """
  Keeps the finished walk of the match-rule search, for review. See "The walk"
  above. A generation on the way is ignored.
  """
  @impl true
  def walk(golden_resource, scope, tenant, rule_set, %{stop_reason: _} = snapshot) do
    run_ref = "match_rules:#{rule_set.id}:#{snapshot.verdicts_digest}"

    Research.keep!(
      "match_rules",
      run_ref,
      kept(snapshot, golden_resource, scope, rule_set),
      tenant
    )
  rescue
    error ->
      Logger.warning("match-rule walk not kept: #{Exception.message(error)}")
      :not_kept
  end

  # A generation on the way: only the finished walk is kept.
  def walk(_golden_resource, _scope, _tenant, _rule_set, _snapshot), do: :not_finished

  # What a review reads of the walk: the best candidates, as the rules they
  # are, and the rules the walk started from, which stay among them as the
  # baseline. Not what each pair scored.
  defp kept(snapshot, golden_resource, scope, rule_set) do
    walked =
      snapshot.evaluated
      |> Enum.sort_by(&{&1.total_score, &1.generation})
      |> Enum.uniq_by(&same_rules(&1.candidate))

    best = Enum.take(walked, @kept)
    root = Enum.find(walked, &(same_rules(&1.candidate) == same_rules(rule_set.rules)))

    evaluated =
      if(root && root not in best, do: best ++ [root], else: best)
      |> Enum.map(fn result ->
        %{
          "candidate" => result.candidate,
          "proposer" => to_string(result.proposer),
          "total_score" => result.total_score,
          "error_score" => result.error_score,
          "complexity_score" => result.complexity_score
        }
      end)

    %{
      evaluated: evaluated,
      generations_run: snapshot.generations_run,
      seed: Map.get(snapshot, :seed, 0),
      verdicts_digest: snapshot.verdicts_digest,
      base: %{
        "id" => rule_set.id,
        "golden_resource" => golden_resource,
        "scope" => scope,
        "combine" => rule_set.combine || "weighted_mean",
        "rules" => rule_set.rules
      }
    }
    |> then(fn kept ->
      case Map.get(snapshot, :stop_reason) do
        nil -> kept
        reason -> Map.put(kept, :stop_reason, reason)
      end
    end)
  end

  defp same_rules(rules), do: Enum.sort_by(rules, & &1["name"])

  @impl true
  def verdicts(golden_resource, _scope, tenant) do
    # Pairs checking a blocking key measure blocking only: rules are fit on
    # the pairs blocking produces (`AshEnterprise.Mdm.ShadowKeys`).
    decided =
      MatchCandidate
      |> Ash.Query.filter(status in [:confirmed, :rejected] and is_nil(shadow_keys))
      |> candidates(tenant)

    undone = undone(tenant)
    overridden = MapSet.new(undone, & &1.id)

    said =
      for candidate <- decided, not MapSet.member?(overridden, candidate.id) do
        {candidate, if(candidate.status == :confirmed, do: :match, else: :non_match), true}
      end

    judged = said ++ Enum.map(undone, &{&1, :non_match, false})
    rules = scored_by(golden_resource, tenant)

    for {candidate, verdict, measure?} <- judged, {:ok, scored_by} <- [rules.(candidate)] do
      %{
        id: candidate.id,
        explanation: candidate.explanation,
        comparisons: candidate.comparisons,
        rule_set_hash: candidate.rule_set_hash,
        scored_by: scored_by,
        verdict: verdict,
        measure?: measure?
      }
    end
  end

  @doc """
  Which rules scored a candidate, for the versions of one rule set: a function
  from a candidate to `{:ok, rules}`, `{:ok, nil}` when it was scored by one of
  them but nothing says which, or `:other` when another rule set scored it.
  """
  @spec scored_by(String.t(), term()) ::
          (MatchCandidate.t() -> {:ok, [map()] | nil} | :other)
  def scored_by(golden_resource, tenant) do
    sets =
      MatchRuleSet
      |> Ash.Query.filter(golden_resource == ^golden_resource)
      |> Ash.Query.select([:content_hash, :rules])
      |> Ash.read!(tenant: tenant, authorize?: false)

    by_hash = Map.new(sets, &{&1.content_hash, &1.rules})
    names = MapSet.new(sets, fn set -> MapSet.new(set.rules, & &1["name"]) end)

    fn
      %{rule_set_hash: hash} when is_binary(hash) ->
        with :error <- Map.fetch(by_hash, hash), do: :other

      %{explanation: %{} = explanation} ->
        if MapSet.member?(names, MapSet.new(Map.keys(explanation))), do: {:ok, nil}, else: :other

      _never_scored ->
        :other
    end
  end

  # Merges of two people that no longer stand. The observed person is the one a
  # merge of the pair absorbs, so if it stands alone now, somebody took it back.
  defp undone(tenant) do
    merged =
      MatchCandidate
      |> Ash.Query.filter(
        status in [:confirmed, :auto_merged] and not is_nil(staged_record.mapped[:person_id]) and
          staged_record.mapped[:person_id] != type(golden_id, :string)
      )
      |> Ash.Query.load(
        staged_record: Ash.Query.select(AshEnterprise.Mdm.StagedRecord, [:mapped])
      )
      |> candidates(tenant)

    absorbed = Enum.map(merged, & &1.staged_record.mapped["person_id"])

    standing =
      Person
      |> Ash.Query.filter(id in ^absorbed and merged == false)
      |> Ash.Query.select([:id])
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> MapSet.new(& &1.id)

    Enum.filter(merged, &MapSet.member?(standing, &1.staged_record.mapped["person_id"]))
  end

  # Read as the machine, like the matcher that scored them: what leaves here is
  # ids, outcomes and scores.
  defp candidates(query, tenant) do
    query
    |> Ash.Query.sort(id: :asc)
    |> Ash.read!(tenant: tenant, authorize?: false)
  end
end
