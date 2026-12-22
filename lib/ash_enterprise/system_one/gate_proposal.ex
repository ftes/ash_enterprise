defmodule AshEnterprise.SystemOne.GateProposal do
  @moduledoc """
  A proposed pre-flight gate table, drafted by the gate-question Space from
  the recorded corpus — and nothing live until a person lands it
  (ADR 0096, ADR 0079; the synthesis plan's S3, second half).

  The mechanism mirrors `LawProposal` and `DmnTableProposal`:

  * **Propose** is machinery. It files the candidate table — the full DMN
    XML of a model that builds on the root the walk started from — with
    its lineage (the base digest, seed, stats, scores), a digest of the
    corpus it was mined from, the held-out measure that informs the
    person, and the candidate model's canonical key. The XML must render
    through `Boxic.DMN.load_xml/1` at propose time; an artifact that does
    not render is refused, never remembered broken.
  * **Confirm** is a person's act (the person check, no system actor,
    agent or engine). Nothing registers on confirmation: `to_xml/1` renders
    the file the proposal targets and the mined table's bytes — complete
    and loadable, but without the hand-written rule descriptions, which
    the DMN loader does not retain (`docs/BLEEDING-EDGE.md` §3). The
    person reads the rendered table, inserts the mined rule into their own
    `priv/decisions/agent_gate_rules.dmn` at the position they choose, and
    keeps their file's provenance descriptions — governance by
    construction. The landing PR's own `AshAgentTools.Gate.verify/1` plus
    the harness's gated release are the evidence (ADR 0058); this resource
    remembers the decision, it does not gate the release.
  * **Reject** declines; the table's canonical key joins the proposal
    memory, and the sleep pass will not re-file it.

  Everything here is structural — DMN XML, digests, counts, scores — no
  record's values and no person's prose.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_gate_proposals"
    repo AshEnterprise.Repo
  end

  greenmask do
    keep(:xml, because: "the proposed DMN table itself; no record values")
    keep(:held_out, because: "held-out precision and counts; no record values")
    keep(:scores, because: "error and per-case scores; no record values")
    keep(:search_stats, because: "search counts and stop reason; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :status, :atom do
      allow_nil? false
      public? true
      default :proposed
      constraints one_of: [:proposed, :confirmed, :rejected]
      description "The ADR 0079 lifecycle: proposed until a person confirms or rejects."
    end

    attribute :base_digest, :string do
      allow_nil? false
      public? true
      description "The canonical key of the root table the walk built on: what was extended."
    end

    attribute :xml, :string do
      allow_nil? false
      public? true
      constraints trim?: false

      description "The proposed table's full DMN XML as mined: complete and loadable, but without the hand-written rule descriptions the loader does not retain. The person inserts the mined rule into their own file, keeping their file's provenance."
    end

    attribute :content_hash, :string do
      allow_nil? false
      public? true
      writable? false

      description "SHA-256 over the exact XML bytes: what was reviewed is what would land."
    end

    attribute :model_digest, :string do
      allow_nil? false
      public? true
      writable? false

      description "The Space's canonical key for the candidate model: the rejection memory's key."
    end

    attribute :corpus_digest, :string do
      allow_nil? false
      public? true
      description "Digest over the corpus requests the search mined from (Gate 0 split identity)."
    end

    attribute :held_out, :map do
      allow_nil? false
      public? true
      default %{}

      description "The held-out measure: precision, false allows, false denies, n. What informs the person."
    end

    attribute :proposer, :string do
      allow_nil? false
      public? true
      description "The learner that drafted the table and its version."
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
      description "The winner's error, complexity and per-case scores."
    end

    attribute :confirmed_by, :string do
      allow_nil? true
      public? true
      writable? false
      description "The person who confirmed — the author of record (ADR 0028)."
    end

    attribute :rejected_by, :string do
      allow_nil? true
      public? true
      writable? false
      description "The person who rejected."
    end

    create_timestamp :proposed_at
    update_timestamp :decided_at
  end

  policies do
    # Confirming or declining a gate table is a person's act (ADR 0047):
    # the person gate precedes the bypasses — a bypass only covers what
    # follows it.
    policy action([:confirm, :reject]) do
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
      Files a mined gate table: the XML must render, the canonical keys are
      derived, and nothing else happens — no file changes, no live gate.
      """

      accept [
        :base_digest,
        :xml,
        :corpus_digest,
        :held_out,
        :proposer,
        :search_seed,
        :search_stats,
        :scores
      ]

      change AshEnterprise.SystemOne.GateProposal.Changes.CompileTable
    end

    update :confirm do
      description "A person adopts the table: they land its bytes at priv/decisions/agent_gate_rules.dmn."
      accept []
      require_atomic? false

      validate attribute_equals(:status, :proposed) do
        message "only a proposed table can be confirmed"
      end

      change {AshEnterprise.SystemOne.DmnTableProposal.Changes.RecordPerson, to: :confirmed_by}
      change set_attribute(:status, :confirmed)
    end

    update :reject do
      description "A person declines the table; its canonical key joins the proposal memory."
      accept []

      validate attribute_equals(:status, :proposed) do
        message "only a proposed table can be rejected"
      end

      change {AshEnterprise.SystemOne.DmnTableProposal.Changes.RecordPerson, to: :rejected_by}
      change set_attribute(:status, :rejected)
    end
  end

  @doc """
  Renders a proposal as the exact landing: the repo-relative file path and
  the XML bytes — the person's act declares; this renders.
  """
  @spec to_xml(term()) :: %{required(String.t()) => String.t()}
  def to_xml(proposal) do
    %{"file" => "priv/decisions/agent_gate_rules.dmn", "xml" => proposal.xml}
  end
end
