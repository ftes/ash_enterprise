defmodule AshEnterprise.Mdm.MatchRuleProposal do
  @moduledoc """
  A proposed new version of a tenant's match rules, learned from what its
  stewards already decided (S1-84, ADR 0047: only a person adopts).

  `propose` (`AshMdm.Changes.ProposeMatchRules`) reads the active rule set and
  every decided pair (`AshEnterprise.Mdm.MatchLearning`), splits them by
  candidate id into a tune set and a held-out set (70/30, S1-108), and looks for
  better rules on the tune set only: other weights, rules dropped because their
  agreement meant nothing, and rules nobody wrote (`AshMdm.Induction`). The
  winner is written as a draft successor rule set. Before anyone can act on it,
  the proposal replays the verdicts under both versions through the tenant's
  band table and keeps what it found:

    * `replay`: how many verdicts were replayed or skipped, how many pairs
      would change band and in which direction, the split, and under `held_out`
      the measure on the held-out set only: per version its bands, its agreement
      with the stewards, its precision and recall, and the lift in each;
    * `held_out_n` and `held_out_evidence`: how many held-out verdicts were
      replayed, and whether that reaches the minimum (10). Below it the evidence
      is `:insufficient` and there is no precision, recall or lift to read, never
      a lift computed from nothing;
    * `changed_pairs`: each pair whose band would move, on either side of the
      split;
    * `flips`: how many of those moves would undo a steward's decision. A
      proposal with flips is `flagged`.

  A person reads it in sentences (`changes_text`, `evidence_text`), computed from
  the two rule sets and the replay, never written by a model: what they approve
  is what will run.

  `AshEnterprise.Mdm.LearnMatchRulesWorker` proposes at night. It files only a
  change the verdicts clearly support (`automatic`), one at a time, and never a
  change somebody declined (`change_key`).

  Nothing changes matching until a person activates it. `activate` is a person's
  act, gated by the person check and a grant, and it activates the draft through
  `MatchRuleSet.activate` as that person, so the rule set's own gate and
  ash_mdm's refusals apply. A proposal whose base is no longer the active rule
  set is stale and cannot be activated. `reject` declines it; its draft stays a
  draft and scores nothing. The held-out lift informs the person; it does not
  gate activation, any more than flips do.

  **The bands do not come with the rules.** The published table's thresholds were
  chosen for the scores the old rules gave, so learned rules merge nothing on
  their own until a table is certified for them: what it would admit goes to a
  steward (`AshEnterprise.Mdm.LearnedRules`). The pairs already waiting are
  scored again under the new rules (`AshEnterprise.Mdm.RescoreWorker`).

  The surface is `AshEnterpriseWeb.A2ui.MdmMatchRuleProposalUI`.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Mdm,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    policies?: false

  use AshMdm.Resources,
      {:match_rule_proposal,
       repo: AshEnterprise.Repo,
       table: "mdm_match_rule_proposals",
       tenant?: true,
       rule_set: AshEnterprise.Mdm.MatchRuleSet,
       source: AshEnterprise.Mdm.MatchLearning}

  alias AshEnterprise.Mdm.MatchRuleSet
  alias AshMdm.Calculations.MatchText

  @words AshEnterprise.Mdm.MatchWords

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml). The
  # replay holds candidate ids, bands, scores and counts, and the tuning report rule
  # names and weights: nothing a person wrote and no record's values.
  greenmask do
    keep(:tuning, because: "rule names, weights and rates; no record values")
    keep(:replay, because: "counts, bands and ratios over steward verdicts; no record values")

    keep(:changed_pairs,
      because: "candidate ids with their verdict, bands and scores; no record values"
    )
  end

  calculations do
    calculate :flagged, :boolean, expr(flips > 0) do
      public? true
      description "The proposal would undo at least one steward decision."
    end

    calculate :changes_text,
              :string,
              {MatchText, of: :changes, rule_set: MatchRuleSet, words: @words} do
      public? true
      description "What the proposed rules do differently from the active ones, in sentences."
    end

    calculate :evidence_text, :string, {MatchText, of: :evidence, words: @words} do
      public? true

      description "What the proposal was learned from, how it did on verdicts it did not learn from, and what it would move or undo."
    end

    calculate :changed_pairs_text, :string, AshEnterprise.Mdm.Calculations.ChangedPairsText do
      public? true
      description "The pairs whose band would move, one per line."
    end
  end

  # Newly activated rules reach the pairs already waiting.
  changes do
    change AshEnterprise.Mdm.Changes.RescoreWaiting, on: [:update], where: [action_is(:activate)]
  end

  policies do
    # Adopting or declining a proposal is a person's act (ADR 0047), so the
    # person gate precedes the bypasses: no system actor, agent or engine
    # reaches these actions, and a person still needs the update grant below.
    policy action([:activate, :reject]) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
    end

    # Proposing is machinery the platform may run on its own.
    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if AshPlatform.Security.Checks.RoleGrant
      authorize_if AshPlatform.Security.Checks.SharedWithActor
      authorize_if AshPlatform.Security.Checks.HierarchyGrant
    end
  end
end
