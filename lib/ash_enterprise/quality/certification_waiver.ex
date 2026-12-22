defmodule AshEnterprise.Quality.CertificationWaiver do
  @moduledoc """
  A waiver of one criterion of a certification candidate (JRN-91), in table
  `quality_certification_waivers`: a QA person's written decision to certify although the
  evidence for the criterion was `insufficient`.

  `waive` is a person's act and is checked before it is written
  (`AshEnterprise.Quality.Certification.Changes.Waive`,
  `AshAcceptance.Certification.check_waiver/3`): only a criterion whose effective verdict is
  `insufficient`, never `not_met`; only with a written reason; only by a person who holds
  the QA role; once per criterion; and not after signing has started. The statement names
  each waiver by criterion, reason and the person who made it.

  Append-only: there is no update or destroy. A waiver written in error is undone by not
  signing the candidate.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Quality,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:waive]

  postgres do
    table "quality_certification_waivers"
    repo AshEnterprise.Repo

    references do
      reference :candidate, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    create :waive do
      description "Waive an insufficient criterion of a candidate, with a written reason."
      accept [:candidate_id, :criterion, :reason]
      change AshEnterprise.Quality.Certification.Changes.Waive
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :criterion, :string do
      allow_nil? false
      public? true
      constraints max_length: 255
    end

    attribute :reason, :string do
      allow_nil? false
      public? true
      constraints min_length: 1, max_length: 2000
      description "Why the criterion is certified although its evidence was insufficient."
    end

    attribute :waived_by_id, :uuid do
      allow_nil? false
      public? true
      writable? false
    end
  end

  relationships do
    belongs_to :candidate, AshEnterprise.Quality.CertificationCandidate do
      allow_nil? false
      public? true
      attribute_writable? true
    end
  end

  identities do
    identity :unique_criterion, [:candidate_id, :criterion]
  end

  greenmask do
    keep(:reason, because: "a reviewer's note about a release, not about a person")
  end

  @doc "The waiver as `AshAcceptance.Certification` reads it."
  @spec as_rule(struct()) :: map()
  def as_rule(waiver),
    do: %{"criterion" => waiver.criterion, "reason" => waiver.reason, "by" => waiver.waived_by_id}
end
