defmodule AshEnterprise.SystemOne.DmnTableProposal do
  @moduledoc """
  A proposed decision-table artifact drafted by symbolic induction, filed for
  a person to adopt (the artifact gate; synthesis plan Phase 2; ADR 0096,
  ADR 0047, ADR 0058, ADR 0079).

  The search proposes; a person decides. `propose` is machinery: it files
  the artifact — the exact DMN XML a search winner encodes to — together
  with its lineage (the learner and its seed, the search's honest stats, the
  scores, a digest of the cases it was scored on, the Gate 0 split manifest
  when the cases carry splits, and the out-of-model share of the advisory
  posterior). The XML is validated at propose time: an artifact that does
  not render is refused, never remembered broken. `content_hash` is derived,
  so what was reviewed is what would go live.

  `activate` is a person's act, gated by the person check and a grant: it
  saves the XML as the decision key's draft `Definition` in the proposal's
  own tenant and stamps the person as author of record
  (`AshEnterprise.Execution.Approver` — the approver when an agent's request
  was approved by someone else). Nothing publishes here. The draft flows to
  the existing gates: a band-table key is certified and published through
  `AshEnterprise.SystemOne.BandTablePublication.CertifyAndPublish`
  (whose verifier refuses an unpublished draft, so two competing drafts
  cannot exist), and any other key goes through the definition's own
  governed publish — with its impact report measured where that applies.

  `reject` declines the artifact; nothing was ever saved, so there is
  nothing to clean up. `decided_at` is stamped on either decision.

  Like `QuestionProposal`, the mechanism is generic: it knows nothing about
  what the decision decides. Every field here is structural — declaration
  text, digests, counts, scores — no record's values and no person's prose.
  """

  @type t :: %__MODULE__{}

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_dmn_table_proposals"
    repo AshEnterprise.Repo
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  # The XML is the proposed declaration itself and the rest is counts, digests
  # and scores: structural content, no record values, nothing a person wrote.
  greenmask do
    keep(:xml, because: "the proposed DMN declaration itself; no record values")
    keep(:search_stats, because: "search counts and stop reason; no record values")
    keep(:scores, because: "error, complexity and per-case scores; no record values")
    keep(:split_manifest, because: "split hashes and counts; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :status, :atom do
      allow_nil? false
      public? true
      default :proposed
      constraints one_of: [:proposed, :activated, :rejected]

      description "The ADR 0079 lifecycle: proposed until a person activates or rejects it."
    end

    attribute :decision_key, :string do
      allow_nil? false
      public? true

      description "The decision the artifact proposes a table for; activation saves it as this key's draft definition."
    end

    attribute :name, :string do
      allow_nil? false
      public? true
      description "Display name for the proposed table."
    end

    attribute :xml, :string do
      allow_nil? false
      public? true
      constraints trim?: false

      description "The proposed DMN document, byte-faithful. Validated to render at propose time."
    end

    attribute :content_hash, :string do
      allow_nil? false
      public? true
      writable? false

      description "SHA-256 over the XML, derived at propose time: what was reviewed is what would go live."
    end

    attribute :baseline_content_hash, :string do
      allow_nil? true
      public? true

      description "The content hash of the definition this artifact amends, when one exists."
    end

    attribute :proposer, :string do
      allow_nil? false
      public? true
      description "The learner that drafted the artifact and its version (ADR 0047 lineage)."
    end

    attribute :search_seed, :integer do
      allow_nil? false
      public? true
      description "The deterministic seed of the search that produced the winner."
    end

    attribute :search_stats, :map do
      allow_nil? false
      public? true
      default %{}

      description "The search's honest outcome: evaluations, pruned, invalid, crashed, generations, stop reason."
    end

    attribute :scores, :map do
      allow_nil? false
      public? true
      default %{}

      description "The winner's error, complexity, structural distance, total and per-case scores."
    end

    attribute :cases_digest, :string do
      allow_nil? false
      public? true
      description "SHA-256 over the canonical form of the cases the artifact was scored on."
    end

    attribute :split_manifest, :map do
      allow_nil? true
      public? true

      description "The Gate 0 split manifest (Splits) when the cases were drawn under splits."
    end

    attribute :posterior_unknown_share, :float do
      allow_nil? true
      public? true
      constraints min: 0.0, max: 1.0

      description "The advisory posterior's out-of-model share; how much the search admits it cannot explain."
    end

    attribute :activated_by, :string do
      allow_nil? true
      public? true
      writable? false

      description "The person who activated the proposal — the author of record (ADR 0028)."
    end

    attribute :rejected_by, :string do
      allow_nil? true
      public? true
      writable? false
      description "The person who rejected the proposal."
    end

    create_timestamp :proposed_at
    update_timestamp :decided_at
  end

  policies do
    # Adopting or declining an artifact is a person's act (ADR 0047), so the
    # person gate precedes the bypasses — a bypass only covers what follows it:
    # no system actor, agent or engine reaches these actions, and a person
    # still needs the grants below.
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

  actions do
    read :read do
      primary? true
    end

    create :propose do
      description """
      Files a search winner as a proposal: the XML must render, the content
      hash is derived, and nothing else happens — no draft, no definition.
      """

      accept [
        :decision_key,
        :name,
        :xml,
        :baseline_content_hash,
        :proposer,
        :search_seed,
        :search_stats,
        :scores,
        :cases_digest,
        :split_manifest,
        :posterior_unknown_share
      ]

      change AshEnterprise.SystemOne.DmnTableProposal.Changes.ValidateXml
    end

    update :activate do
      description "A person adopts the artifact: its XML becomes the key's draft definition, saved as them."
      accept []
      require_atomic? false

      validate attribute_equals(:status, :proposed) do
        message "only a proposed artifact can be activated"
      end

      change AshEnterprise.SystemOne.DmnTableProposal.Changes.SaveDraftDefinition
      change set_attribute(:status, :activated)
    end

    update :reject do
      description "A person declines the artifact: nothing was saved, so nothing is cleaned up."
      accept []

      validate attribute_equals(:status, :proposed) do
        message "only a proposed artifact can be rejected"
      end

      change {AshEnterprise.SystemOne.DmnTableProposal.Changes.RecordPerson, to: :rejected_by}
      change set_attribute(:status, :rejected)
    end
  end
end
