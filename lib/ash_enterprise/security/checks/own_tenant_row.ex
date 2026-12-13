defmodule AshEnterprise.Security.Checks.OwnTenantRow do
  @moduledoc """
  The row is one of the actor's tenant, on a resource where nothing else says so.

  Most resources need nothing here: the data layer filters by the call's tenant, and on a
  call that names none a `:global` grant is bounded to the context's
  (`AshPlatform.Security.Checks.RoleGrant`). Two kinds do:

    * a resource that holds tenants' rows without multitenancy, so a `:global` grant on
      it alone reaches every tenant's;
    * a tenant-scoped resource any signed-in person reads, with no grant. There a call that
      names no tenant, as a person of no organization makes, has no grant to bound it.

  Each says whose a row is in its own way:

  | Resource | The row is the tenant's when |
  |---|---|
  | `Accounts.Organization` | it is the tenant |
  | `Accounts.User` | it is the actor, or the person's business unit is in the tenant; a person placed in no unit yet is in no tenant |
  | `SystemOne.Fact` | its scope names the tenant, or what admitted it (a banding, a person's verdict, an answer on a paper) is in the tenant |
  | any other, such as `Compliance.EventLog` | its `organization_id` is the tenant |

  A person in no business unit yet stays in reach of whoever the grants let read users:
  they belong to no tenant, and placing them is how they come to belong to one.

  ## Beside the union, not in it

  Each resource declares this as a policy of its own, so a call needs both: the grant
  union says whether the actor may, and this says on whose rows. It stands in for the data
  layer's tenancy and takes nothing from any grant within the tenant. System actors never
  reach it, because their bypass comes first. An actor with no tenant reaches no row.

  It never grants. A policy that applies alone authorizes by itself, so this one applies
  only where a policy that asks for a grant, or for a person, does: on a resource with the
  inherited union, its condition includes `AshPlatform.Security.Checks.GrantReach`.

  ## Never queries

  The tenant is on the actor's precomputed context. What ties a row to it is part of the
  filter, and runs in the database with the read.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Accounts.{BusinessUnit, Organization, User}
  alias AshEnterprise.Documents.PaperAnswer
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.SystemOne.{Banding, Fact, HumanVerdict}

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(_opts), do: "the row is the actor's tenant's"

  @impl true
  def filter(actor, %{resource: resource}, _opts) do
    case ActorContext.for_actor(actor) do
      %{organization_id: nil} -> false
      context -> rows(resource, context)
    end
  end

  defp rows(Organization, %{organization_id: tenant}), do: expr(id == ^tenant)

  defp rows(User, %{organization_id: tenant, user_id: user_id}) do
    expr(
      id == ^user_id or is_nil(owning_business_unit_id) or
        exists(
          BusinessUnit,
          id == parent(owning_business_unit_id) and organization_id == ^tenant
        )
    )
  end

  defp rows(Fact, %{organization_id: tenant}) do
    expr(
      get_path(scope, ["organization"]) == ^to_string(tenant) or
        exists(Banding, id == parent(admission_id) and organization_id == ^tenant) or
        exists(HumanVerdict, id == parent(admission_id) and organization_id == ^tenant) or
        exists(PaperAnswer, id == parent(admission_id) and organization_id == ^tenant)
    )
  end

  # A resource with neither a case above nor the column has no row to call the tenant's.
  defp rows(resource, %{organization_id: tenant}) do
    if Ash.Resource.Info.attribute(resource, :organization_id),
      do: expr(organization_id == ^tenant),
      else: false
  end
end
