defmodule AshEnterprise.Credentialing.Credential do
  @moduledoc """
  A clinician's licence or certification, recorded at the clinic and activated with the
  registry before the clinician may practise there.

  Invented rather than adopted: the vendored CDM corpus models customers, activities
  and service, and has no entity for a professional qualification. This resource is
  the clinic scenario's own noun and holds only what the scenario uses. `status` is its
  lifecycle (`pending`, then `active`), so the Dataverse Active/Inactive pair is left
  off (`lifecycle?: false`).

  ## Activation is governed

  `activate_credential` reaches the registry (`AshEnterprise.Credentialing.RegistryApi`, declared
  operations over HTTP),
  so its effects declaration says so:

    * `kind: :edit`, not destructive, and not idempotent: the registry takes no
      idempotency key, and each activation it accepts is an entry of its own;
    * `open_world?: true`: the registry is outside this application, so the act cannot
      share a transaction with its invocation's completion;
    * `approval: :four_eyes` by the credentialing committee, a member other than the
      requester, valid for three days;
    * `reconcile_with: :lookup_activation`, the read that asks the registry whether an
      activation it may have accepted happened. So an activation whose answer was lost
      (the worker died after the registry accepted it, failure scenario F2) becomes
      `outcome_unknown` and is settled by asking, never by activating again.

  Request it with `request_activation` (the credentialing workspace's button), or through
  `AshEnterprise.Execution.invoke/4` with the target
  `"AshEnterprise.Credentialing.Credential.activate_credential"` and the arguments
  `%{"id" => credential_id}`. The action itself has no code interface, and refuses to run
  except by its own invocation (`AshAgent.Validations.Governed`).

  ## Evidence checks

  `check_documents` and `check_expiry` are the checks a credentialing process runs side by
  side, as service tasks through their invocations
  (`AshEnterprise.Process.ActionInvoker`'s `check_licence_documents` and
  `check_licence_expiry`). Each refuses with a business error a diagram's error boundary
  catches (`AshEnterprise.Credentialing.Actions.CheckEvidence`).

  `request_documents` is the case's request for a missing document: it writes the request
  (`AshEnterprise.Credentialing.DocumentEvent`) and nothing else, so the credential's own
  row, and any approval bound to its version, is not touched. `open_case` starts the case
  (`AshEnterprise.Credentialing.CaseProcess`) as the person asking.

  ## The number is a secured column

  Reading a credential does not show its number: that takes a role granting the column's
  own privilege, `prvReadCredential.number` (`secured_fields`, `AshEnterprise.Platform.Resource`).
  A committee member reviewing an activation sees that the clinician holds a licence
  and when it expires; the coordinator who records it, and the Administrator, see the
  number. Without the grant it reads as `%Ash.ForbiddenField{}`, and a search on it
  matches nothing. `document_findings` masks the licence number the reader found the same
  way (`AshEnterprise.Credentialing.Findings`).

  ## Who issued it

  `issuer` names the body that issued the credential, the licensing board or certifying
  body, as the coordinator recorded it. It is the issuer's name, not an identifier a
  verifier can resolve, and it is not a secured column: a committee member weighing an
  activation reads who stands behind the licence. Credentials recorded before it existed
  read `nil` until corrected.

  `correct` changes the credential's number, issuing body or expiry date; a field it is not
  given keeps its value. A correction while an activation waits for approval moves the
  credential's version on, so the approval no longer holds (failure scenario F4).
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Credentialing,
    ownership: :user_owned,
    lifecycle?: false,
    secured_fields: [:number],
    extra_extensions: [AshAgent.Effects]

  postgres do
    table "credentialing_credentials"
    repo AshEnterprise.Repo

    # ctrl+k finds a credential by either reference (`AshEnterprise.Surfaces.Search`), within
    # one organization.
    custom_indexes do
      index [:organization_id, :number]
      index [:organization_id, :registry_reference]
    end
  end

  effects do
    action :activate_credential,
      kind: :edit,
      read_only?: false,
      destructive?: false,
      idempotent?: false,
      open_world?: true,
      approval: :four_eyes,
      approver_role: :credentialing_committee,
      approval_expires_in: [days: 3],
      intent: :execute,
      reconcile_with: :lookup_activation

    action :lookup_activation,
      kind: :fetch,
      destructive?: false,
      idempotent?: true,
      open_world?: true,
      intent: :inspect

    action :request_activation,
      kind: :edit,
      destructive?: false,
      open_world?: false,
      intent: :propose

    action :correct,
      kind: :edit,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :execute

    action :check_documents,
      kind: :read,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect

    action :check_expiry,
      kind: :read,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect

    action :request_documents,
      kind: :edit,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :execute,
      edits: [{AshEnterprise.Credentialing.DocumentEvent, [:create]}]

    action :open_case,
      kind: :edit,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :execute
  end

  attributes do
    uuid_primary_key :id

    attribute :kind, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:licence, :certification]
    end

    attribute :number, :string do
      allow_nil? false
      public? true
      sensitive? true
      constraints max_length: 64
      description "The number the issuing body gave the credential."
    end

    attribute :issuer, :string do
      public? true
      constraints max_length: 200
      description "The body that issued the credential: the licensing board or certifying body."
    end

    attribute :expires_on, :date do
      public? true
    end

    attribute :status, :atom do
      allow_nil? false
      public? true
      default :pending
      constraints one_of: [:pending, :active]
    end

    attribute :registry_reference, :string do
      public? true
      constraints max_length: 128
      description "The registry's reference for the activation."
    end

    attribute :registry_call_id, :uuid do
      public? false

      description """
      The correlation id of the outbound call that wrote `registry_reference`: the call's own
      id (`AshOperations`' `meta.correlation_id`), never read from the call's payload. It is
      not personal data. What explains the reference joins on it (ADR 0078).
      """
    end

    attribute :activated_at, :utc_datetime_usec do
      public? true
    end
  end

  relationships do
    belongs_to :clinician, AshEnterprise.Credentialing.Clinician do
      allow_nil? false
      public? true
    end

    has_many :licence_documents, AshEnterprise.Credentialing.LicenceDocument do
      public? true
    end
  end

  calculations do
    calculate :title, :string, AshEnterprise.Credentialing.Calculations.CredentialTitle do
      public? true

      description "Its kind, whose it is and who issued it, such as Licence, Imogen Hale, Example Physiotherapy Board: what tells it from another."
    end

    calculate :short_title,
              :string,
              {AshEnterprise.Credentialing.Calculations.CredentialTitle, whose?: false} do
      public? true

      description "Its kind and who issued it, such as Licence, Example Physiotherapy Board: what tells it from the clinician's other credentials."
    end

    calculate :document_findings,
              :string,
              AshEnterprise.Credentialing.Calculations.DocumentFindings do
      public? true

      description "What the licence reader found in the credential's documents, and the lines it cites."
    end
  end

  actions do
    defaults [:read]

    create :record do
      description "Record a clinician's credential, pending activation."
      accept [:kind, :number, :issuer, :expires_on, :clinician_id]
      change set_attribute(:owner_id, actor(:id))
      change set_attribute(:owner_type, :user)
      change set_attribute(:owning_user_id, actor(:id))
      change set_attribute(:owning_business_unit_id, actor(:owning_business_unit_id))
    end

    update :correct do
      description "Correct the credential's number, issuing body or expiry date."
      accept [:number, :issuer, :expires_on]
    end

    action :request_activation, :map do
      description """
      Ask for the credential to be activated with the registry. Nothing changes until a
      member of the credentialing committee other than you approves it: the result is the
      request, with its status and the link where it waits for approval.
      """

      argument :record_id, :uuid, allow_nil?: false, public?: true

      run {AshEnterprise.Execution.Actions.RequestInvocation,
           target: :activate_credential, rename: %{record_id: "id"}}
    end

    update :activate_credential do
      description "Activate the credential with the registry, and record the registry's reference."
      accept []
      # The registry is called before the update's transaction opens, which needs the record.
      require_atomic? false
      validate {AshAgent.Validations.Governed, invocation: AshEnterprise.Execution.Invocation}
      change AshEnterprise.Credentialing.Changes.ActivateInRegistry
    end

    action :lookup_activation, :map do
      description "Ask the registry whether it activated the credential."
      argument :id, :uuid, allow_nil?: false
      run AshEnterprise.Credentialing.Actions.LookupActivation
    end

    action :check_documents, :map do
      description """
      Check that a licence document is filed for the credential. Refuses with
      `licence_document_missing` when none is.
      """

      argument :id, :uuid, allow_nil?: false
      run {AshEnterprise.Credentialing.Actions.CheckEvidence, check: :documents}
    end

    action :check_expiry, :map do
      description """
      Check that the credential states an expiry date that has not passed. Refuses with
      `expiry_date_missing` or `credential_expired`.
      """

      argument :id, :uuid, allow_nil?: false
      run {AshEnterprise.Credentialing.Actions.CheckEvidence, check: :expiry}
    end

    action :request_documents, :map do
      description """
      Ask for the licence document the credential lacks. Records the request once per
      execution of the case's task that asks.
      """

      argument :id, :uuid, allow_nil?: false
      run AshEnterprise.Credentialing.Actions.RequestDocuments
    end

    action :open_case, :map do
      description """
      Open the credential's case: the credentialing process, started as you. Asking again
      while the case is open returns it.
      """

      argument :record_id, :uuid, allow_nil?: false, public?: true
      run AshEnterprise.Credentialing.Actions.OpenCase
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    transform(:number, :hash)
  end
end
