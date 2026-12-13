defmodule AshEnterprise.SystemOne.InductionRefutation do
  @moduledoc """
  A machine-recorded refutation of an induction candidate: the recorded
  example that defeats it, kept so the next search does not waste its budget
  re-deriving the same loser (ADR 0096; the synthesis plan's counterexample
  loop).

  This is NOT a rejection and it suppresses nothing a person sees. Only a
  person's `reject` writes a rejection key under ADR 0079; a refutation is
  search hygiene written by machinery — an input to the next proposer run,
  advisory like everything else induction produces. A later search may still
  re-derive a refuted candidate; the ledger only makes re-deriving it a
  choice rather than an accident.

  The row carries digests and references, never fact values: `canonical_key`
  (the candidate's content digest), `refuting_case_ref` (the subject or case
  that defeats it) and `refuting_digest` (a digest of the defeating facts).
  Erasure of the subject leaves digests, which are safe by construction
  (ADR 0067). `lineage` holds the search's seed, generation and key digests —
  no record values, so the greenmask copy keeps them.

  Writes are machinery (the harness that ran the search), append-only: two
  refutations of the same candidate against different cases are two rows,
  and suppression reads deduplicate by key.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_induction_refutations"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :space],
        name: "system_one_induction_refutations_tenant_space_idx"
    end
  end

  # ADR 0032: digests and references only; no record values anywhere on the row.
  greenmask do
    keep(:lineage, because: "search seed, generation and candidate key digests; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :space, :string do
      allow_nil? false
      public? true
      description "Which search space the candidate belongs to, e.g. \"rules_separator\"."
    end

    attribute :canonical_key, :string do
      allow_nil? false
      public? true
      description "The candidate's content digest, as the space canonicalises it."
    end

    attribute :refuting_case_ref, :string do
      allow_nil? false
      public? true
      description "The recorded case (subject or pair id) that defeats the candidate."
    end

    attribute :refuting_digest, :string do
      allow_nil? true
      public? true
      description "Digest of the defeating facts; never the facts themselves."
    end

    attribute :reason, :string do
      allow_nil? true
      public? true
      description "Why the candidate is refuted, e.g. \"planted counterexample\"."
    end

    attribute :lineage, :map do
      allow_nil? false
      default %{}
      public? true

      description "Search provenance: seed, generation, proposer, run digest. Digests and counts only."
    end

    attribute :recorded_by, :string do
      allow_nil? false
      default "ash_induction"
      public? true
    end

    create_timestamp :inserted_at
  end

  policies do
    # Recording is machinery (the harness that ran the search); reading is a
    # tenant person's, and the system actor bypasses both. Nothing here
    # decides, so nothing is person-only (ADR 0079: only a person's reject
    # writes a rejection key — this ledger is not that).
    policy action_type(:create) do
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    policy action_type(:read) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    # Any person reads these, with no grant, so nothing else bounds a call that names no
    # tenant: the refutation is the reader's tenant's.
    policy action_type(:read) do
      authorize_if AshEnterprise.Security.Checks.OwnTenantRow
    end
  end

  actions do
    create :record do
      accept [:space, :canonical_key, :refuting_case_ref, :refuting_digest, :reason, :lineage]

      description "Appends one refutation. Append-only: never updated."
    end

    read :read do
      primary? true
    end

    read :for_space do
      argument :space, :string, allow_nil?: false
      filter expr(space == ^arg(:space))
      prepare build(sort: [inserted_at: :desc])
    end

    destroy :destroy do
      description "Tenant cleanup of refutations; erasure flows treat digests as safe."
    end
  end
end
