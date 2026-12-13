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

  Whose a row is, resource by resource, is `AshEnterprise.Security.TenantRows`. To it this
  adds, on `Accounts.User`, the actor themselves and, for the platform operator alone, the
  people in no business unit.

  A person in no business unit belongs to no tenant, so no tenant's administrator reaches
  them, whatever their grants. The platform operator
  (`c:AshAgent.Approval.Authority.operator?/1`) does, and places them
  (`AshEnterprise.Security.Checks.UnplacedPeople`).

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

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Security.{ActorContext, TenantRows}

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(_opts), do: "the row is the actor's tenant's"

  @impl true
  def filter(actor, %{resource: resource}, _opts) do
    case ActorContext.for_actor(actor) do
      %{organization_id: nil} -> false
      context -> rows(resource, context, actor)
    end
  end

  defp rows(User, %{organization_id: tenant, user_id: user_id}, actor) do
    theirs = expr(id == ^user_id or ^TenantRows.filter(User, tenant))

    if Authority.operator?(actor),
      do: expr(^theirs or is_nil(owning_business_unit_id)),
      else: theirs
  end

  # A resource nothing ties to a tenant has no row to call the tenant's.
  defp rows(resource, %{organization_id: tenant}, _actor),
    do: TenantRows.filter(resource, tenant) || false
end
