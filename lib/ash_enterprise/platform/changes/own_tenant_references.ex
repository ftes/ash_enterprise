defmodule AshEnterprise.Platform.Changes.OwnTenantReferences do
  @moduledoc """
  A person refers only to rows of their own tenant.

  The grant union says who may write a row, and the data layer whose row it is. Neither
  looks at the ids written into it, and a foreign key asks only whether the row exists. So
  without this an administrator could place a person in another organization's unit, issue a
  key for another organization's person, or share another organization's record, each
  through an action they are allowed on a row of their own.

  Every resource's creates and updates carry it
  (`AshEnterprise.Platform.TenantReferences`, which also says which columns refer to a row).
  For each one the write sets or changes, the row it names must be the tenant's:

    * the tenant is the write's own, or on a resource the data layer does not scope
      (`Accounts.User`, `Accounts.ApiKey`) the actor's;
    * a row the data layer scopes is the tenant's when it is found in it, and any other when
      `AshEnterprise.Security.TenantRows` says so;
    * a process or decision definition of the platform organization is the baseline every
      tenant runs (`AshEnterprise.Process.Resolver`), so every tenant refers to it;
    * a row nothing ties to a tenant, such as a privilege, is everyone's to refer to.

  ## What a refusal says

  "does not exist", on the column: the same words a foreign key answers an id that is
  nobody's with, and the same error whether the id is another tenant's or nobody's. A caller
  learns only that it is not theirs. An archived row is not found, so it is refused too.

  An action's own validation that looks at the row it names runs earlier, and would answer
  for another tenant's row in its own words. It asks `refers_within_tenant?/3` first and
  leaves a row that is not the tenant's to this.

  ## Who is checked

  A person, and an automation principal acting for one, whatever `authorize?` says: a write
  made in a person's name stays in their tenant. A system actor, and a write with no actor,
  are the platform's own (a seed, a projection, a job) and cross tenants by design, as they
  do at the tenant boundary (`AshPlatform.Security.Checks.ForeignTenant`).

  One write is let through to any tenant: the platform operator placing a person who is in
  no business unit (`AshEnterprise.Security.Checks.UnplacedPeople`). That person is in no
  tenant yet, and placing them is how they come to be in one.

  ## When it runs

  Before the action and after authorization, so a caller who may not write learns nothing,
  and once every change of the action has set what it sets. It is not a policy check: it
  reads, one query for each reference that changed. The actor's own id, unit and teams are
  on their context and cost none.
  """

  # GAP: a base resource that keeps references in the tenant (lukegalea/ash_platform#19)

  use Ash.Resource.Change

  alias Ash.Error.Changes.InvalidAttribute
  alias Ash.Resource.Info
  alias AshEnterprise.Accounts.{BusinessUnit, Organization, Team, User}
  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Platform.TenantReferences
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Security.{ActorContext, TenantRows}
  alias AshPlatform.SystemActor

  require Ash.Query

  @baseline [AshEnterprise.Bpmn.Definition, AshEnterprise.Decisions.Definition]

  @impl true
  def change(changeset, _opts, context) do
    if checked?(context.actor),
      do: Ash.Changeset.before_action(changeset, &check(&1, context.actor)),
      else: changeset
  end

  # An atomic update has no hooks to wait for: what it writes is already known.
  @impl true
  def atomic(changeset, _opts, context) do
    if checked?(context.actor),
      do: {:ok, check(changeset, context.actor)},
      else: {:ok, changeset}
  end

  # Reads the tenant's rows as they are now, for a write made as of any instant: a
  # reference is checked when it is made.
  @impl true
  def temporal_safe?(_opts), do: true

  @doc """
  Whether what `column` is being set to is a row `actor` may refer to: what the write will be
  held to. True of an unset column, and of an actor who is not checked.
  """
  @spec refers_within_tenant?(Ash.Changeset.t(), atom(), term()) :: boolean()
  def refers_within_tenant?(changeset, column, actor) do
    reference = Enum.find(changed(changeset), &match?({^column, _target, _id}, &1))

    not checked?(actor) or is_nil(reference) or
      allowed(changeset, reference, tenant(changeset, actor), actor) == {:ok, true}
  end

  defp checked?(nil), do: false
  defp checked?(%SystemActor{} = actor), do: not SystemActor.privileged?(actor)
  defp checked?(%ActorContext{system?: system?}), do: not system?
  defp checked?(_person_or_principal), do: true

  defp check(changeset, actor) do
    case changed(changeset) do
      [] -> changeset
      changed -> check(changeset, changed, actor)
    end
  end

  defp check(changeset, changed, actor) do
    tenant = tenant(changeset, actor)

    Enum.reduce(changed, changeset, fn {column, _target, _id} = reference, changeset ->
      case allowed(changeset, reference, tenant, actor) do
        {:ok, true} ->
          changeset

        {:ok, false} ->
          error = InvalidAttribute.exception(field: column, message: "does not exist")
          Ash.Changeset.add_error(changeset, error)

        {:error, error} ->
          Ash.Changeset.add_error(changeset, error)
      end
    end)
  end

  defp allowed(changeset, {column, target, id}, tenant, actor) do
    if places_unplaced?(changeset, column, actor) do
      exists?(BusinessUnit, id)
    else
      own = AshPlatform.Security.ActorContext.attached(actor)
      of_tenant?(resolve(target, changeset), id, tenant, own)
    end
  end

  # The references this write sets to something they were not.
  defp changed(changeset) do
    for {column, target} <- TenantReferences.references(changeset.resource),
        id = written(changeset, column),
        is_binary(id),
        changeset.action_type == :create or id != Map.get(changeset.data, column),
        do: {column, target, id}
  end

  # An atomic update may hold a plain value as an atomic; an expression is the action's own,
  # never a caller's input.
  defp written(changeset, column) do
    case Map.fetch(changeset.attributes, column) do
      {:ok, id} -> id
      :error -> Keyword.get(changeset.atomics, column)
    end
  end

  # A resource the data layer does not scope has no tenant of its own, and one named on the
  # call is the caller's word.
  defp tenant(changeset, actor) do
    scoped = if Info.multitenancy_strategy(changeset.resource), do: scoped_tenant(changeset)

    scoped || ActorContext.for_actor(actor).organization_id
  end

  defp scoped_tenant(%{to_tenant: tenant}) when not is_nil(tenant), do: tenant
  defp scoped_tenant(%{data: %{organization_id: tenant}}) when is_binary(tenant), do: tenant
  defp scoped_tenant(_changeset), do: nil

  defp places_unplaced?(
         %{resource: User, action_type: :update, data: %User{owning_business_unit_id: nil}},
         :owning_business_unit_id,
         actor
       ),
       do: Authority.operator?(actor)

  defp places_unplaced?(_changeset, _column, _actor), do: false

  defp resolve({:principal, type}, changeset) do
    if Ash.Changeset.get_attribute(changeset, type) == :team, do: Team, else: User
  end

  defp resolve({:named_by, column}, changeset),
    do: {:record_of, named_resource(Ash.Changeset.get_attribute(changeset, column))}

  defp resolve(resource, _changeset), do: resource

  defp named_resource(name) do
    module = Module.safe_concat([name])
    if Code.ensure_loaded?(module) and Info.resource?(module), do: module
  rescue
    ArgumentError -> nil
  end

  # What the actor's context already answers: themselves, their unit and their teams.
  defp of_tenant?(target, id, tenant, %{organization_id: tenant} = own) do
    if own?(target, id, own), do: {:ok, true}, else: of_tenant?(target, id, tenant)
  end

  defp of_tenant?(target, id, tenant, _own), do: of_tenant?(target, id, tenant)

  defp own?(User, id, own), do: id == own.user_id
  defp own?(BusinessUnit, id, own), do: id == own.business_unit_id
  defp own?(Team, id, own), do: id in own.team_ids
  defp own?(_target, _id, _own), do: false

  defp of_tenant?(_target, _id, nil), do: {:ok, false}
  defp of_tenant?({:record_of, nil}, _id, _tenant), do: {:ok, false}
  defp of_tenant?(Organization, id, tenant), do: {:ok, id == to_string(tenant)}

  # A share reaches whoever it names, so a row nothing ties to a tenant is nobody's to share.
  defp of_tenant?({:record_of, resource}, id, tenant), do: found?(resource, id, tenant, false)
  defp of_tenant?(resource, id, tenant), do: found?(resource, id, tenant, true)

  defp found?(resource, id, tenant, untied) when resource in @baseline do
    with {:ok, false} <- in_tenant?(resource, id, tenant, untied) do
      case Resolver.platform_tenant() do
        nil -> {:ok, false}
        platform -> in_tenant?(resource, id, platform, untied)
      end
    end
  end

  defp found?(resource, id, tenant, untied), do: in_tenant?(resource, id, tenant, untied)

  defp in_tenant?(resource, id, tenant, untied) do
    cond do
      not match?([_key], Info.primary_key(resource)) ->
        {:ok, false}

      Info.multitenancy_strategy(resource) ->
        resource |> row(id) |> Ash.exists(tenant: tenant, authorize?: false)

      theirs = TenantRows.filter(resource, tenant) ->
        resource |> row(id) |> Ash.Query.filter(^theirs) |> Ash.exists(authorize?: false)

      true ->
        {:ok, untied}
    end
  end

  # In any tenant: only the operator's placement of an unplaced person asks this.
  defp exists?(resource, id), do: resource |> row(id) |> Ash.exists(authorize?: false)

  defp row(resource, id) do
    [key] = Info.primary_key(resource)
    Ash.Query.filter_input(resource, %{key => id})
  end
end
