defmodule AshEnterprise.Quality.CertificationReviewItem do
  @moduledoc """
  One review item of a certification candidate (JRN-91), and the QA decision on it, in
  table `quality_certification_review_items`: a model answer no certified band admitted
  (`AshAcceptance.Review.items/1`), which a person decides before the candidate can be
  signed.

  `ingest` writes the items (`record`, the machinery's) with what a reviewer needs: the
  criterion, the claim, the model's verdict, band and written reason, each atom it cited or
  shortlisted (`cited_atoms`: id, kind, text, digest, and the figure's SHA-256 for a figure)
  and the item's own `item_digest`, which binds a decision to that evidence.

  A person who holds the QA role decides an item once, with an optional reason:

    * **`admit`**: the criterion holds there (`"supports"`);
    * **`reject`**: it does not (`"contradicts"`);
    * **`cannot_tell`**: the evidence cannot say (`"insufficient"`).

  Each is checked before it is written (`AshEnterprise.Quality.Certification.Changes.Decide`):
  a person without the QA role, a decision once signing has started, a decision on a
  superseded candidate or on evidence other than the item's, and a second decision are all
  refused. A model's `supports` is never a criterion's `met` without one: only the effective
  verdicts (`AshAcceptance.Review.effective/2`) count, and a decision is the only way an
  item's answer enters them.

  Served by `AshEnterpriseWeb.A2ui.CertificationReviewUI`; an item's figure by
  `AshEnterpriseWeb.CertificationFigureController`.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Quality,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:admit, :reject, :cannot_tell],
    machinery_only: [:record]

  alias AshEnterprise.Quality.Certification.{Calculations, Changes}

  postgres do
    table "quality_certification_review_items"
    repo AshEnterprise.Repo

    references do
      reference :candidate, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    read :review_queue do
      description "The items of candidates still in review or being signed, in review order."
      filter expr(candidate.status in [:in_review, :signing])
      prepare build(sort: [criterion: :asc, kind: :asc, observation: :asc, locale: :asc])
    end

    create :record do
      description "Write one review item of an ingested candidate."

      accept [
        :candidate_id,
        :item_key,
        :item_digest,
        :criterion,
        :criterion_version,
        :kind,
        :observation,
        :locale,
        :claim,
        :model_verdict,
        :band,
        :model_reason,
        :cited_atoms,
        :figure_sha256
      ]
    end

    update :admit do
      description "Decide that the criterion holds there: the model's `supports`, confirmed."
      accept []
      require_atomic? false
      argument :reason, :string, constraints: [max_length: 2000]
      argument :item_digest, :string
      argument :candidate_digest, :string
      argument :tree_id, :string
      change {Changes.Decide, decision: "supports"}
    end

    update :reject do
      description "Decide that the criterion does not hold there."
      accept []
      require_atomic? false
      argument :reason, :string, constraints: [max_length: 2000]
      argument :item_digest, :string
      argument :candidate_digest, :string
      argument :tree_id, :string
      change {Changes.Decide, decision: "contradicts"}
    end

    update :cannot_tell do
      description "Decide that the evidence cannot say whether the criterion holds there."
      accept []
      require_atomic? false
      argument :reason, :string, constraints: [max_length: 2000]
      argument :item_digest, :string
      argument :candidate_digest, :string
      argument :tree_id, :string
      change {Changes.Decide, decision: "insufficient"}
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :item_key, :string do
      allow_nil? false
      public? true
      constraints max_length: 32
      description "The item's id in the candidate (`AshAcceptance.Review.item_id/4`)."
    end

    attribute :item_digest, :string do
      allow_nil? false
      public? true
      constraints match: ~r/\A[0-9a-f]{64}\z/
      description "The SHA-256 of the item: its claim, the model's answer and its evidence."
    end

    attribute :criterion, :string do
      allow_nil? false
      public? true
      constraints max_length: 255
    end

    attribute :criterion_version, :string do
      public? true
      constraints max_length: 64
    end

    attribute :kind, :string do
      allow_nil? false
      public? true
      constraints match: ~r/\A(?:judged|contradiction|prose)\z/
    end

    attribute :observation, :string do
      public? true
      constraints max_length: 255
    end

    attribute :locale, :string do
      public? true
      constraints max_length: 16
    end

    attribute :claim, :string do
      public? true
      constraints max_length: 4000
      description "What the criterion claims there."
    end

    attribute :model_verdict, :string do
      public? true
      constraints max_length: 32
      description "The model's answer: supports, contradicts or insufficient."
    end

    attribute :band, :string do
      public? true
      constraints max_length: 32
      description "The band the answer fell in; no certified band admitted it."
    end

    attribute :model_reason, :string do
      public? true
      constraints max_length: 8000
      description "The model's written reason."
    end

    attribute :cited_atoms, {:array, :map} do
      allow_nil? false
      public? true
      default []
      description "Each atom the model cited or shortlisted: id, kind, text, digest, figure."
    end

    attribute :figure_sha256, :string do
      public? true
      constraints match: ~r/\A[0-9a-f]{64}\z/
      description "The figure the item's evidence shows, by its SHA-256 in the evidence store."
    end

    attribute :decision, :string do
      public? true
      constraints match: ~r/\A(?:supports|contradicts|insufficient)\z/
      description "The QA decision: supports, contradicts or insufficient. Empty until decided."
    end

    attribute :decision_reason, :string do
      public? true
      constraints max_length: 2000
    end

    attribute :decided_by_id, :uuid, public?: true
    attribute :decided_at, :utc_datetime_usec, public?: true
  end

  relationships do
    belongs_to :candidate, AshEnterprise.Quality.CertificationCandidate do
      allow_nil? false
      public? true
      attribute_writable? true
    end
  end

  calculations do
    calculate :decidable,
              :boolean,
              expr(is_nil(decision) and candidate.status == :in_review) do
      public? true
      description "Whether the item still takes a decision."
    end

    calculate :figure_review, :map, Calculations.FigureReview do
      public? true

      description "The item's figure as a review citation: where it is served, and whether decided."
    end

    calculate :cited_evidence, {:array, :map}, Calculations.CitedEvidence do
      public? true
      description "The atoms the model cited, as labeled pairs."
    end
  end

  identities do
    identity :unique_item, [:candidate_id, :item_key]
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:claim, because: "an acceptance criterion's claim, product text, not a person's")

    keep(:model_reason,
      because: "a model's reason over demo or pseudonymised journey runs (L2)"
    )

    keep(:cited_atoms,
      because: "evidence atoms of demo or pseudonymised journey runs (L2): text and digests"
    )

    keep(:decision_reason, because: "a reviewer's note about a release, not about a person")
  end

  @doc "The decision as `AshAcceptance.Review.check_decision/3` and the certification read it."
  @spec as_rule(struct()) :: map()
  def as_rule(item) do
    %{
      "item" => item.item_key,
      "item_digest" => item.item_digest,
      "decision" => item.decision,
      "by" => item.decided_by_id,
      "reason" => item.decision_reason
    }
  end
end
