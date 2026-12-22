defmodule AshEnterprise.Quality.CertificationCandidate do
  @moduledoc """
  A certification candidate of one source tree (JRN-91), in table
  `quality_certification_candidates`: the `AshAcceptance.Candidate` a certifying run
  compiled, kept as written (`content`), and where its certification stands.

  ## Lifecycle

      in_review ── first signature ──▶ signing ── second signature ──▶ signed ── revoke ──▶ revoked
          │                               │
          └──── a newer candidate of the same line ────▶ superseded

    * **`ingest`** (the machinery's: the certifying run's job, as the `oban` system actor)
      keeps a candidate that verifies (`AshAcceptance.Candidate.verify/1`, format 2, a full
      commit SHA) and writes its review items
      (`AshEnterprise.Quality.CertificationReviewItem`). Its `author_id` is the person who
      triggered the certifying run, who may never sign it. An
      older candidate of the same `line` still in review or signing is `superseded`, so a
      decision on it is stale.
    * **`mark_signing`**, **`mark_signed`** and **`supersede`** are the machinery's: only
      a signature's or an ingest's own write path moves a candidate
      (`AshEnterprise.Quality.CertificationSignature`). The second signature writes the
      statement (`AshAcceptance.Certification.statement/2`), its digest, and
      `expires_at`.
    * **`revoke`** (a person, with a written reason) takes a certification out of force.
    * **`release_gate`** answers whether a deploy of a tree may go ahead
      (`AshEnterprise.Quality.Certification.release_gate/3`). It reads only, and fails
      closed.
    * **`export_statement`** is the signed certification's in-toto statement.

  `content` is never written again after `ingest`: no action accepts it. Should it change
  anyway, every signature stops matching it and the gate refuses the certification.

  Organization-owned and audited: the certification lives in the operating tenant, and a
  person of another tenant reaches none of it.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Quality,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:revoke],
    machinery_only: [:ingest, :mark_signing, :mark_signed, :supersede],
    extra_extensions: [AshStateMachine]

  alias AshEnterprise.Quality.Certification

  postgres do
    table "quality_certification_candidates"
    repo AshEnterprise.Repo
  end

  state_machine do
    state_attribute :status
    initial_states [:in_review]
    default_initial_state :in_review

    transitions do
      transition :mark_signing, from: :in_review, to: :signing
      transition :mark_signed, from: [:in_review, :signing], to: :signed
      transition :supersede, from: [:in_review, :signing], to: :superseded
      transition :revoke, from: [:signing, :signed], to: :revoked
    end
  end

  actions do
    defaults [:read]

    create :ingest do
      description "Keep a candidate a certifying run compiled, and write its review items."
      accept [:line]

      argument :candidate, :map do
        allow_nil? false
        description "The candidate's JSON data (`AshAcceptance.Candidate.to_json/1`)."
      end

      argument :author_id, :uuid do
        allow_nil? false
        description "The person who triggered the certifying run. They cannot sign it."
      end

      change Certification.Changes.Ingest
    end

    update :mark_signing do
      description "The first signature landed."
      accept []
      change transition_state(:signing)
    end

    update :mark_signed do
      description "The last signature landed: keep the statement and when it expires."
      accept []
      require_atomic? false

      argument :statement, :map, allow_nil?: false

      change transition_state(:signed)
      change Certification.Changes.RecordStatement
    end

    update :supersede do
      description "A newer candidate of the same line was ingested."
      accept []
      change transition_state(:superseded)
    end

    update :revoke do
      description "Take a certification out of force, with a written reason."
      accept []
      require_atomic? false

      argument :reason, :string do
        allow_nil? false
        constraints min_length: 1, max_length: 2000
      end

      change transition_state(:revoked)
      change set_attribute(:revoke_reason, arg(:reason))
      change set_attribute(:revoked_by_id, actor(:id))
      change set_attribute(:revoked_at, &DateTime.utc_now/0)
    end

    action :release_gate, :map do
      description """
      Whether a deploy of the tree `tree_commit` may go ahead: only on a signed,
      unexpired, unrevoked certification of exactly that tree whose statement verifies.
      `%{"passed" => boolean, "problems" => [...], ...}`; no certification fails closed.
      """

      argument :tree_commit, :string, allow_nil?: false
      argument :tree_id, :string

      run Certification.Actions.ReleaseGate
    end

    action :export_statement, :map do
      description "A signed certification's in-toto statement."
      argument :record_id, :uuid, allow_nil?: false, public?: true
      run Certification.Actions.ExportStatement
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :line, :string do
      allow_nil? false
      public? true
      default "main"
      constraints max_length: 255
      description "The release line; a newer candidate of a line supersedes one still in review."
    end

    attribute :tree_commit, :string do
      allow_nil? false
      public? true
      constraints match: ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/
      description "The full SHA of the commit the candidate certifies."
    end

    attribute :tree_id, :string do
      public? true
      constraints match: ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/
      description "The SHA of that commit's git tree."
    end

    attribute :digest, :string do
      allow_nil? false
      public? true
      constraints match: ~r/\A[0-9a-f]{64}\z/
      description "The candidate's own digest (`AshAcceptance.Candidate`)."
    end

    attribute :content, :map do
      allow_nil? false
      public? true
      description "The candidate's JSON data, as compiled. Never written again."
    end

    attribute :summary, :map do
      allow_nil? false
      public? true
      default %{}
      description "How many criteria have each verdict."
    end

    attribute :author_id, :uuid do
      allow_nil? false
      public? true
      description "The person who triggered the certifying run. They cannot sign it."
    end

    attribute :signed_at, :utc_datetime_usec, public?: true

    attribute :expires_at, :utc_datetime_usec do
      public? true
      description "After this, the certification no longer lets a deploy through."
    end

    attribute :statement, :map do
      public? true
      description "The in-toto statement the last signature wrote."
    end

    attribute :statement_digest, :string do
      public? true
      constraints match: ~r/\A[0-9a-f]{64}\z/
    end

    attribute :revoked_at, :utc_datetime_usec, public?: true
    attribute :revoked_by_id, :uuid, public?: true

    attribute :revoke_reason, :string do
      public? true
      constraints max_length: 2000
    end
  end

  relationships do
    has_many :review_items, AshEnterprise.Quality.CertificationReviewItem do
      destination_attribute :candidate_id
      public? true
    end
  end

  identities do
    identity :unique_digest, [:digest]
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:content,
      because:
        "a compiled candidate of demo or pseudonymised runs (L2): verdicts, digests, and the seeded world's text"
    )

    keep(:summary, because: "counts of criterion verdicts, no text and no people")

    keep(:statement,
      because: "digests, criterion ids, verdicts and the ids of the people who signed"
    )

    keep(:revoke_reason, because: "a reviewer's note about a release, not about a person")
  end
end
