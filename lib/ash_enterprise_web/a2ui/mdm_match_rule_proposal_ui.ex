defmodule AshEnterpriseWeb.A2ui.MdmMatchRuleProposalUI do
  @moduledoc """
  Proposed match rules (S1-84): better rules learned from the stewards'
  verdicts, for a person to activate or reject
  (`AshEnterprise.Mdm.MatchRuleProposal`).

  A row shows how many changes would undo a steward's decision and whether the
  held-out verdicts were enough to measure a lift (S1-108). Its detail says in
  sentences what the proposed rules do differently, what they were learned from
  and how both versions did on verdicts the learning never saw, or that there
  were too few; and lists every pair that would move.

  * **Activate** adopts the proposal: its rules become the active version and
    the pairs still waiting are scored again. Until a band table is certified
    for the new rules, they merge nothing without a steward.
  * **Reject** declines it: the active rules stay.

  Both run as the clicking person, through the proposal's person gate and
  grants, and are shown only while the proposal is proposed. Proposing is the
  platform's (`AshEnterprise.Mdm.propose_match_rules/2`), never this surface's.

  Served at `/app/mdm/match-rules`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Mdm.MatchRuleProposal
    surface_id "mdm_match_rules"
    title "Proposed match rules"
    record_label "match-rule proposal"

    context :proposal do
      resource AshEnterprise.Mdm.MatchRuleProposal
      picker false
    end

    query :default do
      sortable [:created_on, :status, :flips]
      default_sort created_on: :desc
      page_size 25
      max_page_size 50
    end

    component :table do
      # A narrow column beside its record: the grid stays a grid (ADR 0091,
      # display :compact) — one-line rows, the leading columns that fit.
      display :compact
      fields [:golden_resource, :status, :flips, :held_out_evidence, :created_on]
      read_action :read
      query :default
      row_actions [:activate, :reject]
      select_context :proposal

      row_layout do
        title :golden_resource
        badge :status
        meta [:flips, :held_out_evidence, :created_on]
        columns 2
      end
    end

    component :detail, :proposal_detail do
      context :proposal
      no_record_text "Choose a proposal to see it here."

      fields [
        :golden_resource,
        :status,
        :flagged,
        :held_out_evidence,
        :held_out_n,
        :changes_text,
        :evidence_text,
        :changed_pairs_text,
        :base_rule_set_id,
        :rule_set_id
      ]
    end

    # Record inspector (ADR 0091): the detail sits beside the list as a
    # compact table, not below it. Selecting a row puts the record in the
    # address; at phone width the selection activates the record tab, and
    # the list tab returns.
    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:proposal]

      column :record,
        weight: 2,
        min: 320,
        expanded: true,
        components: [:proposal_detail],
        label: "Record"
    end

    action :activate do
      label "Activate"
      visible_when status: :proposed
    end

    action :reject do
      label "Reject"
      tone :danger
      visible_when status: :proposed
    end

    field :golden_resource do
      label "Rules for"
    end

    field :status do
      label "Status"
    end

    field :flips do
      label "Would undo a steward"
    end

    field :held_out_evidence do
      label "Held-out evidence"
    end

    field :held_out_n do
      label "Held-out verdicts measured"
    end

    field :created_on do
      label "Proposed"
    end

    field :flagged do
      label "Undoes a steward decision"
    end

    field :changes_text do
      label "What would change"
    end

    field :evidence_text do
      label "How it did on past verdicts"
    end

    field :changed_pairs_text do
      label "Pairs that would move"
    end

    field :base_rule_set_id do
      label "Active rule set"
    end

    field :rule_set_id do
      label "Proposed rule set"
    end
  end
end
