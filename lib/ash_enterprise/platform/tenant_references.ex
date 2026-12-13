defmodule AshEnterprise.Platform.TenantReferences do
  @moduledoc """
  What this application adds to `ash_platform`'s check that a person refers only to rows of
  their own tenant (`AshPlatform.Changes.OwnTenantReferences`).

  Named on the base (`AshEnterprise.Platform.Resource`, `:tenant_references`), so every
  resource's creates and updates carry the check. Which columns refer to a row is read from
  each resource (`AshPlatform.Security.TenantReferences`). Declared here:

    * **The evidence store's documents.** `document_version_id` and `source_version_id` name a
      row of a repo of its own, so they are no `belongs_to` and have no foreign key.
    * **Whose a row is**, where the data layer does not say: `AshEnterprise.Security.TenantRows`,
      which the read side asks too.
    * **The baselines.** A process or decision definition of the platform organization is one
      every tenant runs (`AshEnterprise.Process.Resolver`), so every tenant refers to it.
    * **The one write let through to any tenant**: the platform operator placing a person who is
      in no business unit (`AshEnterprise.Security.Checks.UnplacedPeople`). That person is in no
      tenant yet, and placing them is how they come to be in one.

  Any other id a caller may write, such as an occurrence or a provenance pointer, is not
  covered, and `test/ash_enterprise/security/tenant_references_test.exs` fails on a new one
  until it is either declared here or listed there with the reason.
  """

  use AshPlatform.Security.TenantReferences,
    business_unit: AshEnterprise.Accounts.BusinessUnit,
    team: AshEnterprise.Accounts.Team,
    user: AshEnterprise.Accounts.User,
    columns: [
      document_version_id: AshEvidence.DocumentVersion,
      source_version_id: AshEvidence.DocumentVersion
    ]

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Security.TenantRows

  @baseline [AshEnterprise.Bpmn.Definition, AshEnterprise.Decisions.Definition]

  @impl true
  def tenant_filter(resource, tenant), do: TenantRows.filter(resource, tenant)

  @impl true
  def shared_tenants(resource) when resource in @baseline,
    do: List.wrap(Resolver.platform_tenant())

  def shared_tenants(_resource), do: []

  @impl true
  def any_tenant?(
        %{resource: User, action_type: :update, data: %{owning_business_unit_id: nil}},
        :owning_business_unit_id,
        actor
      ),
      do: Authority.operator?(actor)

  def any_tenant?(_changeset, _column, _actor), do: false
end
