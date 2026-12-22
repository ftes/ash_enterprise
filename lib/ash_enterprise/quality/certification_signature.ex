defmodule AshEnterprise.Quality.CertificationSignature do
  @moduledoc """
  One QA signature of a certification candidate (JRN-91), in table
  `quality_certification_signatures`. Two distinct people who hold the QA role sign
  (`AshAcceptance.Certification.required/0`); the person who triggered the certifying
  run cannot.

  `sign` is a person's act, checked before it is written
  (`AshEnterprise.Quality.Certification.Changes.Sign`,
  `AshAcceptance.Certification.check_signature/3`). A signature keeps `signing_digest`,
  the SHA-256 of what it covers: the candidate's digest (every verdict, evidence digest and
  model, prompt and band-table version), its tree, and every decision and waiver. Once one
  signature exists the candidate takes no more decisions or waivers, and if anything a
  signature covers changes anyway, the signatures no longer match and the release gate
  refuses the certification.

  The first signature moves the candidate to `signing`; the second to `signed`, writing
  the in-toto statement. Append-only.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Quality,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:sign]

  postgres do
    table "quality_certification_signatures"
    repo AshEnterprise.Repo

    references do
      reference :candidate, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    create :sign do
      description "Sign a candidate as one of the two QA signers."
      accept [:candidate_id]
      change AshEnterprise.Quality.Certification.Changes.Sign
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :signer_id, :uuid do
      allow_nil? false
      public? true
      writable? false
    end

    attribute :signing_digest, :string do
      allow_nil? false
      public? true
      writable? false
      constraints match: ~r/\A[0-9a-f]{64}\z/
      description "The SHA-256 of what the signature covers."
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
    identity :unique_signer, [:candidate_id, :signer_id]
  end

  @doc "The signature as `AshAcceptance.Certification` reads it."
  @spec as_rule(struct()) :: map()
  def as_rule(signature) do
    %{
      "by" => signature.signer_id,
      "signing_digest" => signature.signing_digest,
      "at" => DateTime.to_iso8601(signature.created_on)
    }
  end
end
