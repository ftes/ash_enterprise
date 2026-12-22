defmodule AshEnterprise.Credentialing.VerifiableCredential do
  @moduledoc """
  A clinician's credential in the vocabulary of the W3C Verifiable Credentials Data Model
  2.0 (<https://www.w3.org/TR/vc-data-model-2.0/>), with its property names in
  snake_case. An ontology facade (ADR 0083) over `AshEnterprise.Credentialing.Credential`:
  no table, every read the credential's own read made as the viewer.

  | VC 2.0 property | Here | From the credential |
  |---|---|---|
  | `id` (4.4) | `id` | `id`: the record's UUID, not a URL a verifier can dereference |
  | `type` (4.5) | `type` | `kind`: `:licence` or `:certification`, without the `VerifiableCredential` term every VC carries |
  | `issuer` (4.7) | `issuer` | `issuer`: the issuing body's name, where the specification asks for a URL or an object with an `id` |
  | `credentialSubject.id` (4.8) | `credential_subject_id` | `clinician_id`: the clinician the credential is about |
  | `validUntil` (4.9) | `valid_until` | `expires_on`: a date, where the specification asks for a date-time stamp |
  | `credentialStatus` (4.10) | `credential_status` | `status`: `:pending` or `:active`, its activation at this clinic, not a status-list entry |
  | a claim about the subject (4.8) | `licence_number` | `number`, a secured column (ADR 0073) |

  What the credential does not hold is not mapped. `registry_reference` is the registry's
  reference for an activation, not who issued the credential, so it is hidden: `issuer`
  comes from the credential's own `issuer`. `activated_at` is when the clinic activated
  it, not when it became valid (`validFrom`), so it is hidden too. A credential recorded
  before its issuer was kept reads `issuer` as `nil`, and explaining it is a gap, not a
  value.

  This vocabulary claims no conformance to the specification: it is not a credential
  document, carries no `@context` and no proof, and is never signed. It names the fields a
  credential record can answer in the specification's words, and nothing else.

  ## Nothing new to see

  A reader gets exactly the credentials and values the credential's own read gives them.
  `licence_number` reads as `%Ash.ForbiddenField{}` to a reader without
  `prvReadCredential.number`, as `number` does at the source. A filter on it, a sort by
  it and a calculation over it are refused as forbidden, where the source answers a
  filter on `number` with no rows: through the façade a question about a withheld value
  is refused rather than answered empty.

  ## Writes

  `correct` runs the credential's own `correct` with a new `valid_until`, a new `issuer`, or
  both, as the caller: one audit event, under the credential. Only what the caller supplies
  is sent, so correcting the issuer keeps the expiry date, and the other way round. `set_credential_status` writes nothing: every
  status is refused with the reason, because activation is the governed
  `activate_credential`, reached only through `request_activation` and a committee
  member's approval, and nothing returns a credential to pending.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Credentialing,
    facade?: true

  @system_column "A platform system column of the source; this vocabulary has no owner, tenant column or provenance of its own."

  attributes do
    attribute :id, :uuid, primary_key?: true, allow_nil?: false, public?: true
    attribute :type, :atom, public?: true, constraints: [one_of: [:licence, :certification]]
    attribute :issuer, :string, public?: true, constraints: [max_length: 200]
    attribute :credential_subject_id, :uuid, public?: true
    attribute :valid_until, :date, public?: true
    attribute :credential_status, :atom, public?: true, constraints: [one_of: [:pending, :active]]

    # Inherited from the source's `number`; the facade never sets it (the verifier refuses a difference).
    attribute :licence_number, :string, public?: true, sensitive?: true
  end

  facade do
    source AshEnterprise.Credentialing.Credential

    map :id, from: :id
    map :type, from: :kind
    map :issuer, from: :issuer
    map :credential_subject_id, from: :clinician_id
    map :valid_until, from: :expires_on
    map :credential_status, from: :status
    map :licence_number, from: :number

    hide :registry_reference,
      because:
        "The registry's reference for the clinic's activation, not the issuer: VC 2.0 `issuer` names who issued the credential, which is mapped from the credential's `issuer`."

    hide :registry_call_id,
      because:
        "The id of the outbound call that returned the registry's reference: how the clinic's own activation is explained, not a part of the credential a VC 2.0 document describes."

    hide :activated_at,
      because:
        "When the clinic activated the credential, not when it became valid: VC 2.0 `validFrom` is the latter, which the credential does not record."

    hide :organization_id, because: @system_column
    hide :owning_team_id, because: @system_column
    hide :owning_user_id, because: @system_column
    hide :owner_type, because: @system_column
    hide :owner_id, because: @system_column
    hide :owning_business_unit_id, because: @system_column
    hide :version_number, because: @system_column
    hide :import_sequence_number, because: @system_column
    hide :overridden_created_on, because: @system_column
    hide :modified_on_behalf_by_id, because: @system_column
    hide :created_on_behalf_by_id, because: @system_column
    hide :modified_by_id, because: @system_column
    hide :created_by_id, because: @system_column
    hide :modified_on, because: @system_column
    hide :created_on, because: @system_column
    hide :archived_at, because: @system_column

    write :correct, via: :correct, accepts: [:valid_until, :issuer]

    route :set_credential_status,
      attribute: :credential_status,
      because:
        "A credential becomes active only through its governed activation: request_activation asks a member of the credentialing committee other than the requester to approve it."
  end
end
