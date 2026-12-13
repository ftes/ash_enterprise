defmodule AshEnterprise.Security.TenantRows do
  @moduledoc """
  Which rows are one tenant's, on a resource the data layer does not scope.

  Most resources are scoped by the data layer (`AshPlatform.Resource`'s `tenant?: true`)
  and need nothing here. The rest hold tenants' rows without it, and each says whose a row
  is in its own way:

  | Resource | The row is the tenant's when |
  |---|---|
  | `Accounts.Organization` | it is the tenant |
  | `Accounts.User` | the person's business unit is in the tenant; a person in no unit is in no tenant |
  | `SystemOne.Fact` | its scope names the tenant, or what admitted it (a banding, a person's verdict, an answer on a paper) is in the tenant |
  | any other with an `organization_id`, such as `Compliance.EventLog` | that is the tenant |
  | any other | nothing says |

  The read side (`AshEnterprise.Security.Checks.OwnTenantRow`) and the write side
  (`AshEnterprise.Platform.Changes.OwnTenantReferences`) both ask here, so a row a person
  may read as their tenant's and a row they may refer to are the same rows.
  """

  alias AshEnterprise.Accounts.{BusinessUnit, Organization, User}
  alias AshEnterprise.Documents.PaperAnswer
  alias AshEnterprise.SystemOne.{Banding, Fact, HumanVerdict}

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @doc "An expression true of `tenant`'s rows of `resource`, or nil where nothing says whose a row is."
  @spec filter(Ash.Resource.t(), Ash.UUID.t()) :: Ash.Expr.t() | nil
  def filter(Organization, tenant), do: expr(id == ^tenant)

  def filter(User, tenant) do
    expr(
      exists(
        BusinessUnit,
        id == parent(owning_business_unit_id) and organization_id == ^tenant
      )
    )
  end

  def filter(Fact, tenant) do
    expr(
      get_path(scope, ["organization"]) == ^to_string(tenant) or
        exists(Banding, id == parent(admission_id) and organization_id == ^tenant) or
        exists(HumanVerdict, id == parent(admission_id) and organization_id == ^tenant) or
        exists(PaperAnswer, id == parent(admission_id) and organization_id == ^tenant)
    )
  end

  def filter(resource, tenant) do
    if Ash.Resource.Info.attribute(resource, :organization_id),
      do: expr(organization_id == ^tenant)
  end
end
