defmodule AshEnterprise.Security.ActorContext do
  @moduledoc """
  This application's actor context: `AshPlatform.Security.ActorContext` over its own
  role, grant, team and business-unit resources, plus the two things only this
  application carries, the task candidacy sets and the feature flags.

  The grant model, what the context holds and why a check never queries are
  documented on `AshPlatform.Security.ActorContext`.

  ## Candidacy

  `task_ids` are the human tasks the actor may act on now — open tasks they
  (or one of their teams) are a candidate for, claimed tasks they hold, never
  one whose maker-checker exclusions name them — answered once by the engine's
  candidacy read. `AshEnterprise.Security.Checks.TaskCandidacy` turns them into
  a read grant on those tasks, so being asked to decide something is enough to
  see it, without a role grant and without a query in the check (ADR 0009,
  note of 2026-10-17).

  `task_instance_ids` are the process instances those tasks belong to, read
  in the same query. `AshEnterprise.Security.Checks.TaskInstance` turns them
  into a read grant on the instance and its tokens: someone asked to decide a
  step may see where that run stands (its flight view), and nothing about
  any other run.

  Two bounds keep the list small. Someone whose roles already read every task
  (a `:global` read on `HumanTask`, as Administrators hold) gets none: the role
  grant reaches every task and act the list would, so it is not loaded. For
  everyone else it holds at most 1,000 tasks, oldest first; a person
  candidate on more than that (a role candidate on a large import's review
  queue) sees the oldest on the board, and a warning is logged. The bound
  limits what they *read* through candidacy, not what they may decide: the
  engine checks candidacy itself when they act, and the steward queue decides
  a candidate without reading its task.

  ## Feature flags

  `flags` are the declared feature flags on for this person in this tenant
  (ADR 0072): the tenant's `AshEnterprise.Flags.Flag` rows, read in one query and
  resolved against the user, their teams, their business unit and its ancestors,
  and a stable percentage bucket (`AshEnterprise.Flags.Targeting`). The unit's
  ancestors cost one more query, and only while some row targets a business
  unit. `AshEnterprise.Flags.enabled?/2` reads the set; no flag is ever read by a
  policy check, since a flag says whether a code path is offered and not who may
  use it.

  ## When it cannot be read

  Building raises `AshPlatform.Security.ActorContext.Unavailable` when a read fails:
  nobody is authorized, or refused, on part of what they hold. What each caller does:

    * a page or an API request ends with 503 (`AshEnterpriseWeb.Plugs.LoadActorContext`,
      `AshEnterpriseWeb.ErrorHTML`);
    * an open page does not handle the event, says so and stays as it is
      (`AshEnterpriseWeb.LiveUserAuth`);
    * an ACP turn ends with an error and runs nothing (`AshEnterprise.Acp.SessionStore`);
    * a job fails and is retried.

  The flags are the exception, because they decide no access: flags that cannot be read are
  logged and count as off. `ensure_readable!/2` is for the reads around a context that an
  actor also comes from (the user, their session token, their start grant): it keeps a read
  that failed from passing for one that found nobody.

  ## Usage

  Built by `AshEnterpriseWeb.Plugs.LoadActorContext` for web requests, and by
  `for_actor/2` anywhere else (Oban jobs, MCP tool calls, tests). Attaching it to
  the actor means `Ash.read(Resource, actor: actor)` needs no extra plumbing.
  """

  use AshPlatform.Security.ActorContext,
    business_unit: AshEnterprise.Accounts.BusinessUnit,
    team_membership: AshEnterprise.Accounts.TeamMembership,
    user_role: AshEnterprise.Security.UserRole,
    team_role: AshEnterprise.Security.TeamRole,
    role_privilege: AshEnterprise.Security.RolePrivilege,
    access_grant: AshEnterprise.Security.AccessGrant,
    automation_role: AshEnterprise.Security.AutomationRole,
    automation_principal: AshEnterprise.Platform.AutomationPrincipal,
    user: AshEnterprise.Accounts.User,
    position: AshEnterprise.Accounts.Position,
    hierarchy: {:ash_enterprise, :hierarchy_security},
    owner_only: {AshEnterprise.Security.Privilege, :owner_only?},
    fields: [task_ids: [], task_instance_ids: [], flags: MapSet.new()],
    carried: [:flags]

  require Ash.Query

  alias AshPlatform.Security.ActorContext.Unavailable

  # The most candidate tasks a context carries (see "Candidacy").
  @max_task_ids 1_000

  @doc """
  Whether `actor` holds the builder capability: the grant
  `AshEnterprise.Security.Privilege.builder_capability/0` reaches, at any depth,
  in the actor's precomputed context.

  This is the public predicate a host (or a package) uses to gate its own builder
  pages, beside `AshEnterprise.Surfaces.Doors.open?(:builder, actor)`. It is
  grant-driven and never a role-name check: a role called "Builder" that holds
  no grant is not a builder, and a role called anything else that holds the
  grant is. Removing the grant row removes the answer with no code change.

  Bypasses get nothing. A system actor, an agent (`SystemActor` named `:ai`) and
  an automation principal have no person's grants, so they are never builders;
  the capability belongs to a person in a tenant. The check reads only the
  context and never queries.
  """
  @spec builder?(term()) :: boolean()
  def builder?(actor) do
    context = for_actor(actor)

    not context.system? and not is_nil(context.user_id) and is_nil(context.automation) and
      reachable?(grant(context, AshEnterprise.Security.Privilege.builder_capability(), :read))
  end

  defp reachable?(%AshPlatform.Security.ActorContext.Grant{} = grant) do
    grant.global? or grant.basic? or MapSet.size(grant.business_unit_ids) > 0
  end

  @doc """
  `:ok` when `error` is an answer from reading `resource` (nobody has that id, or the input
  was not valid), and `Unavailable` raised when the read itself did not work.
  """
  @spec ensure_readable!(Exception.t(), module()) :: :ok
  def ensure_readable!(error, resource) do
    if Ash.Error.to_error_class(error).class in [:unknown, :framework],
      do: raise(Unavailable, resource: resource, error: error),
      else: :ok
  end

  def extend(context, _user, _opts) do
    %{user_id: user_id, team_ids: team_ids, organization_id: tenant} = context

    tasks =
      if reads_every_task?(context.grants), do: [], else: load_tasks(user_id, team_ids, tenant)

    %{
      context
      | task_ids: Enum.map(tasks, & &1.id),
        task_instance_ids:
          tasks |> Enum.map(& &1.instance_id) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
        flags: load_flags(user_id, team_ids, context.business_unit_id, tenant)
    }
  end

  # The human tasks the actor may act on now: open tasks a candidate row names
  # them (or one of their teams) for, and claimed tasks they hold — minus any
  # task whose maker-checker exclusions name them. The engine's own candidacy
  # read (`:awaiting_actor`) answers it, so this is the same set the task
  # board lists and the engine's claim/complete/delegate checks accept, not a
  # second reading of the rows. The person is handed over as a map carrying
  # the team ids just loaded, so the resolver answers `team_ids/2` without a
  # query (and without building this context again).
  #
  # Only live tasks: a decided or cancelled task leaves the set, so it grows
  # with a person's open work, not with their history. Each task comes with
  # its instance id, which is the flight-view grant (`task_instance_ids`).
  defp load_tasks(nil, _team_ids, _tenant), do: []
  defp load_tasks(_user_id, _team_ids, nil), do: []

  defp load_tasks(user_id, team_ids, tenant) do
    tasks =
      AshEnterprise.Bpmn.HumanTask
      |> Ash.Query.for_read(:awaiting_actor, %{},
        actor: %{id: user_id, team_ids: team_ids},
        authorize?: false,
        tenant: tenant
      )
      |> Ash.Query.select([:id, :instance_id])
      # Oldest first, and one past the bound, so an overflow is seen rather
      # than guessed and the work waiting longest is what stays readable.
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.Query.limit(@max_task_ids + 1)
      |> AshPlatform.Security.ActorContext.read_all(tenant)

    if length(tasks) > @max_task_ids do
      require Logger

      Logger.warning(
        "ActorContext: user #{user_id} is a candidate on more than #{@max_task_ids} " <>
          "live tasks; candidacy reads the oldest #{@max_task_ids}. A role that " <>
          "decides this many tasks wants a read grant on HumanTask."
      )

      Enum.take(tasks, @max_task_ids)
    else
      tasks
    end
  end

  # A `:global` read on tasks already reaches every task, and every task act
  # (`RoleGrant` authorizes a generic action on a global grant), so candidacy
  # would add nothing.
  defp reads_every_task?(grants) do
    case Map.get(grants, {inspect(AshEnterprise.Bpmn.HumanTask), :read}) do
      %AshPlatform.Security.ActorContext.Grant{global?: true} -> true
      _narrower -> false
    end
  end

  # The declared flags on for this person: every row of the tenant that is not off,
  # resolved here so a flag check is a set lookup. The business unit's ancestors are
  # read only when a row targets a business unit.
  defp load_flags(nil, _team_ids, _business_unit_id, _tenant), do: MapSet.new()

  defp load_flags(user_id, team_ids, business_unit_id, tenant) do
    rows =
      AshEnterprise.Flags.Flag
      |> Ash.Query.filter(state != :off)
      |> Ash.Query.select([:key, :state, :team_ids, :business_unit_ids, :user_ids, :percentage])
      |> read_for_flags(tenant)

    unit_ids =
      if Enum.any?(rows, &AshEnterprise.Flags.Targeting.needs_units?/1),
        do: units_above(business_unit_id, tenant),
        else: MapSet.new()

    person = %{user_id: user_id, team_ids: team_ids, unit_ids: unit_ids}

    for row <- rows,
        AshEnterprise.Flags.Targeting.on?(row, person),
        into: MapSet.new(),
        do: row.key
  end

  defp units_above(nil, _tenant), do: MapSet.new()

  defp units_above(business_unit_id, tenant) do
    AshEnterprise.Accounts.BusinessUnit
    |> Ash.Query.filter(id == ^business_unit_id)
    |> Ash.Query.select([:id, :path])
    |> read_for_flags(tenant)
    |> case do
      [%{path: path}] -> AshEnterprise.Flags.Targeting.units_on_path(path)
      _none -> MapSet.new()
    end
  end

  # A flag decides no access, so one that cannot be read is off and the context is built.
  defp read_for_flags(query, tenant) do
    AshPlatform.Security.ActorContext.read_all(query, tenant)
  rescue
    error in Unavailable ->
      require Logger
      Logger.error("ActorContext: feature flags count as off: " <> Exception.message(error))
      []
  end
end
