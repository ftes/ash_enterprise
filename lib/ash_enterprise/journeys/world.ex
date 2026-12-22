defmodule AshEnterprise.Journeys.World do
  @moduledoc """
  The world a journey runs in (`AshJourneys.World`): one SYNTHETIC organization,
  seeded the way `mix ash_enterprise.seed` and `mix ash_enterprise.demo` seed one,
  with the people a journey binds.

  Only the browser tier calls it, inside a test's sandbox, before a journey's
  first step.

  ## Bindings

  A journey binds each person as `{kind, name}`: `{:tenant_admin, "admin"}` is the
  organization's administrator, `{:member, "dana"}` a person in its root business
  unit with no role. Each is `<name>@example.com`, so a figure shows the same
  people on every run. A world has exactly one administrator. Each bound user
  carries its kind as `__metadata__.journey_role`, which
  `AshEnterprise.Journeys.Personas` checks a persona's role against.

  Nobody signs in with a password (the browser tier signs a persona in by its
  session cookie), so each person gets a random one.

  ## Packs

  A journey's world may name recipe packs (`world packs: [:offboarding]`). Each is
  made live the way a tenant makes one live, by the `:tenant_admin`, on their own
  grants: they install it (`Subscription.install_pack/2`), publish each process it
  ships, publish each recipe as their standing grant (`publish_granted`), and give
  the `recipe_runner` automation principal a role holding what the pack's steps
  write (`@runner_grants`). A pack with no entry there is refused, so a world never
  publishes a recipe whose steps nothing may run.

  Publishing a recipe is all the world does. Nothing is started here: a process
  starts when a step's action records the event its recipe listens for, and the
  trigger sweep runs (`AshEnterpriseWeb.E2E.JourneyHost.run_scheduled/1` in the
  browser tier, the cron in production).

  ## Timestamps

  `pin_timestamps/3` writes each listed attribute as the world's clock plus its
  offset, with `Ash.Seed.update!/2`, after the records were created through their
  actions. The data stays what the actions made; only the instant it shows is
  chosen, so a figure that displays it is the same on every run.
  """

  @behaviour AshJourneys.World

  require Ash.Query

  alias AshEnterprise.Accounts.Offboarding
  alias AshEnterprise.Automation.Occurrence
  alias AshEnterprise.Bpmn.{Definition, Packs, Subscription}
  alias AshEnterprise.Platform.DemoData
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.StarterRoles
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security
  alias AshEnterprise.Security.ActorContext

  @kinds [:tenant_admin, :member, :match_candidate]
  @organization "Example Corp"

  # What the `recipe_runner` must hold, at global depth, for a pack's steps to run: the
  # pack's own steps read and write these, and nothing more.
  @runner_grants %{
    "offboarding" => [
      {Occurrence, :read},
      {Offboarding, :read},
      {Offboarding, :create},
      {Offboarding, :write}
    ]
  }

  # The people a criterion may name (`fixtures/0`). A journey may bind others; a
  # criterion naming one outside this list is refused when it compiles.
  @fixtures [
    {:tenant_admin, "admin"},
    {:member, "dana"},
    {:tenant_admin, "steward"},
    {:match_candidate, "Cand 1"},
    {:match_candidate, "Cand 2"},
    {:match_candidate, "Cand 3"}
  ]

  @doc "The name of the organization every journey's world seeds."
  @spec organization_name() :: String.t()
  def organization_name, do: @organization

  @doc """
  The people an acceptance criterion may name (`c:AshJourneys.World.fixtures/0`), each
  `{kind, name}` as a journey binds them. Journeys do not read it; `ash_acceptance`
  checks every fixture a criterion names against it.
  """
  @impl true
  def fixtures, do: @fixtures

  @doc "The email the world seeds the person `name` with: `<name>@example.com`."
  @spec email(String.t()) :: String.t()
  def email(name), do: "#{name}@example.com"

  @impl true
  def seed(%{bind: bind} = world, _opts) do
    packs = Enum.map(Map.get(world, :packs) || [], &to_string/1)

    with :ok <- check_kinds(bind),
         :ok <- check_packs(packs),
         [{admin, {:tenant_admin, admin_name}}] <-
           Enum.filter(bind, &match?({_binding, {:tenant_admin, _name}}, &1)) do
      seeded =
        Seeder.seed_tenant(
          name: @organization,
          unique_name: "example",
          email: email(admin_name),
          password: password()
        )

      tenant = seeded.organization.id
      root = DemoData.root_business_unit!(tenant, SystemActor.seed())

      bindings =
        Map.new(bind, fn
          {^admin, _ref} ->
            {admin, role(seeded.user, :tenant_admin)}

          {binding, {:member, name}} ->
            {binding, role(DemoData.ensure_user!(email(name), root, tenant, password()), :member)}

          {binding, {:match_candidate, name}} ->
            {binding, match_candidate(tenant, seeded.user, root, name)}
        end)

      # A steward persona holds the Data Steward role: the verdict actions are
      # person-gated, and the journey's steps run them as the steward.
      if Enum.any?(bind, &match?({_, {:match_candidate, _}}, &1)) do
        Seeder.ensure_role(tenant, :data_steward, dry_run?: false)

        role =
          AshEnterprise.Security.Role
          |> Ash.Query.filter(name == ^StarterRoles.fetch!(:data_steward).name)
          |> Ash.read_one!(tenant: tenant, authorize?: false)

        AshEnterprise.Security.UserRole
        |> Ash.Changeset.for_create(:assign, %{user_id: seeded.user.id, role_id: role.id},
          tenant: tenant,
          authorize?: false
        )
        |> Ash.create!(tenant: tenant, authorize?: false)
      end

      Enum.each(packs, &make_live!(&1, seeded.user, root, tenant))
      {:ok, bindings}
    else
      {:error, _reason} = error -> error
      _not_one -> {:error, "a world binds exactly one {:tenant_admin, name}"}
    end
  end

  @impl true
  def pin_timestamps(bindings, clock, pins) do
    Enum.each(pins, fn {binding, attributes} ->
      values =
        Map.new(attributes, fn {attribute, seconds} ->
          {attribute, DateTime.add(clock, seconds)}
        end)

      Ash.Seed.update!(Map.fetch!(bindings, binding), values)
    end)
  end

  defp check_kinds(bind) do
    case Enum.reject(
           bind,
           &match?({_binding, {kind, name}} when kind in @kinds and is_binary(name), &1)
         ) do
      [] ->
        :ok

      unknown ->
        {:error,
         "unknown bindings #{inspect(unknown)}; a binding is {kind, name}, kind one of #{inspect(@kinds)}"}
    end
  end

  defp check_packs(packs) do
    case Enum.reject(packs, &(&1 in packs())) do
      [] ->
        :ok

      unknown ->
        {:error,
         "this world cannot make #{inspect(unknown)} live: a pack it seeds is one of " <>
           "#{inspect(Map.keys(@runner_grants))}"}
    end
  end

  # The pack goes live as a tenant makes it live: the administrator installs it, publishes
  # its processes, then its recipes as their standing grant, and gives the recipe runner a
  # role holding what the pack's steps write. Each act is the administrator's, on their
  # own grants; only the role's grants are written as the seeder writes roles.
  defp make_live!(pack, admin, root, tenant) do
    :ok = publish_drafts!(pack, admin, tenant)
    grant_runner!(pack, admin, root, tenant)
  end

  @doc """
  Installs `pack` into `tenant` as drafts (`install_drafts!/3`) and publishes them as its
  administrator `admin`: each process, then each recipe as its standing grant. Answers `:ok`
  or raises. A person's act on a deployment we operate; the seeded world and tests do it
  here.
  """
  @spec publish_drafts!(String.t(), struct(), Ash.UUID.t()) :: :ok
  def publish_drafts!(pack, admin, tenant) do
    opts = admin_opts(admin, tenant)
    installed = install_drafts!(pack, admin, tenant)

    for key <- Map.keys(installed.processes),
        do: Definition.publish!(draft!(Definition, key, tenant), opts)

    for key <- Map.keys(installed.recipes),
        do: Subscription.publish_granted!(draft!(Subscription, key, tenant), opts)

    :ok
  end

  @doc """
  Installs `pack` into `tenant` as drafts, as its administrator `admin`, on their own grants
  (`Subscription.install_pack/2`), and returns what the pack holds. Installing again installs
  nothing more. Nothing installed runs until a person publishes it.
  """
  @spec install_drafts!(String.t(), Ash.Resource.record(), Ash.UUID.t()) :: map()
  def install_drafts!(pack, admin, tenant) do
    {:ok, installed} = Subscription.install_pack(pack, admin_opts(admin, tenant))
    installed
  end

  @doc """
  Gives the `recipe_runner` automation principal of `tenant` a role holding what `pack`'s
  steps write (`runner_grants/1`), scoped to `root`, unless it already holds that role there.
  The role's grants are written as the seeder writes roles; the assignment is `admin`'s act.
  """
  @spec grant_runner!(String.t(), Ash.Resource.record(), map(), Ash.UUID.t()) :: :ok
  def grant_runner!(pack, admin, root, tenant) do
    runner =
      DemoData.ensure_role!(
        "Recipe runner (#{pack})",
        "What the #{pack} pack's steps write, held by the recipe runner.",
        DemoData.privileges_for(Map.fetch!(@runner_grants, pack)),
        :global,
        root,
        tenant,
        SystemActor.seed()
      )

    held? =
      Security.AutomationRole
      |> Ash.Query.filter(
        principal == :recipe_runner and role_id == ^runner.id and
          scoping_business_unit_id == ^root.id
      )
      |> Ash.exists?(authorize?: false, tenant: tenant)

    unless held? do
      Security.AutomationRole.assign!(
        %{principal: :recipe_runner, role_id: runner.id, scoping_business_unit_id: root.id},
        admin_opts(admin, tenant)
      )
    end

    :ok
  end

  @doc "The packs a world may name: those whose steps a runner role is declared for."
  @spec packs() :: [String.t()]
  def packs, do: Enum.filter(Packs.names(), &Map.has_key?(@runner_grants, &1))

  defp admin_opts(admin, tenant),
    do: [
      actor: ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant)),
      tenant: tenant
    ]

  defp draft!(resource, key, tenant) do
    resource
    |> Ash.Query.filter(key == ^key and status == :draft)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
    |> case do
      nil -> raise "the pack installed no draft #{inspect(resource)} #{key}"
      draft -> draft
    end
  end

  # A review-banded candidate the journey's steps can open by name: the same
  # seven production actions the browser fixture runs
  # (`AshEnterprise.Mdm.TestSupport.staged_candidate!/4`), with the candidate's
  # staged label carrying the bind name.
  defp match_candidate(tenant, admin, _root, name) do
    candidate =
      DemoData.review_candidates(tenant, admin, 1, prefix: name)
      |> List.first()

    Ash.Resource.put_metadata(candidate, :journey_record, name)
  end

  defp role(user, kind), do: Ash.Resource.put_metadata(user, :journey_role, kind)

  defp password, do: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
end
