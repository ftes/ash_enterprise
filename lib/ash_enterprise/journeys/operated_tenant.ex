defmodule AshEnterprise.Journeys.OperatedTenant do
  @moduledoc """
  The one tenant operated journey runs act in, on a deployment we operate: the organization
  named by a fixed slug (`slug/0`), its synthetic personas, and the runner's credentials.

  An operated run (`AshEnterprise.Journeys.OperatedRun`) walks a journey against the
  deployment itself, so its personas are real accounts there. Keeping them in a tenant of
  their own means a run never acts on anyone else's people, and its audit rows, tasks and
  findings are its own.

  ## Who is in it

  The journeys that are evidence (`journeys/0`: the configured journeys whose metadata
  names controls) declare the people their world binds, as `{kind, name}`. Here each is
  the account `journeys-<name>@example.com` (`email/1`): the `:tenant_admin` is the
  organization's administrator, created with it, and each `:member` is a person in its
  root business unit with no role. Every journey must bind the same administrator.

  ## Preparing it

  `prepare!/1` (`mix ash_enterprise.journeys.operated.prepare`) creates what is missing and
  changes nothing that is there, so running it twice changes nothing the second time. It
  never chooses among other tenants and writes to none of them, and it refuses before it
  writes anything when one of its addresses already belongs to a person in another tenant.

    * the organization, with its administrator (`AshEnterprise.Platform.Seeder.seed_tenant/1`);
    * each member, as a confirmed account in the root business unit;
    * each pack the journeys' worlds name, installed as drafts by the administrator
      (`AshEnterprise.Journeys.World.install_drafts!/3`), and the recipe runner's role for
      it (`AshEnterprise.Journeys.World.grant_runner!/4`). Publishing the processes and the
      recipes is a person's act, not this module's;
    * an API key for the administrator, which begins and finishes runs; a new one only when
      none is live for more than `rotation_days/0` more days, the older ones then revoked.

  The leaver is the member a journey deactivates. It is the same account on every run:
  beginning a run activates it again (`AshEnterprise.Journeys.OperatedRun`), so the tenant
  does not grow by a person a day.

  ## The credentials file

  The administrator's key and every persona's password are written to one JSON file, mode
  0600, and nowhere else: never printed, never returned. The runner reads it
  (`JOURNEYS_CREDENTIALS_FILE`):

      {"key": "aek_…",
       "personas": {"admin": {"email": "journeys-admin@example.com", "password": "…"}, …}}

  The file is the only copy. A tenant that exists without its file is refused, rather than
  given new passwords nobody asked for; restore the file from where it was kept.
  """

  require Ash.Query

  alias AshEnterprise.Accounts.{ApiKey, BusinessUnit, Organization, User}
  alias AshEnterprise.Journeys.World
  alias AshEnterprise.Platform.{DemoData, Seeder, SystemActor}

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @slug "journeys"
  @name "Operated journeys"
  @key_name "Operated journey runs"
  @rotation_days 14

  @doc "The operated tenant's `unique_name`."
  @spec slug() :: String.t()
  def slug, do: @slug

  @doc "The account of the person a journey's world binds as `{kind, name}`, here."
  @spec email(String.t()) :: String.t()
  def email(name), do: "#{@slug}-#{name}@example.com"

  @doc "A new key is issued when the live one has no more than this many days left."
  @spec rotation_days() :: pos_integer()
  def rotation_days, do: @rotation_days

  @doc "Whether `organization` is the operated tenant."
  @spec operated?(Organization.t() | Ash.UUID.t() | nil) :: boolean()
  def operated?(%Organization{unique_name: unique_name}), do: to_string(unique_name) == @slug

  def operated?(id) when is_binary(id) do
    case Ash.get(Organization, id, authorize?: false) do
      {:ok, organization} -> operated?(organization)
      {:error, _} -> false
    end
  end

  def operated?(_other), do: false

  @doc "The operated tenant, or `nil` when it has not been prepared."
  @spec find() :: Organization.t() | nil
  def find do
    Organization
    |> Ash.Query.filter(unique_name == ^@slug)
    |> Ash.read_one!(authorize?: false)
  end

  @doc """
  The configured journeys (`config :ash_journeys, journeys:`) whose metadata names
  controls, as `%{id => %{module: module, ir: ir}}`: the journeys operated runs are of.
  """
  @spec journeys() :: %{String.t() => %{module: module(), ir: map()}}
  def journeys do
    {:ok, declared} = AshJourneys.Lock.declared(Application.get_env(:ash_journeys, :journeys, []))

    declared
    |> Enum.filter(fn {_id, %{ir: ir}} ->
      get_in(ir, ["metadata", "controls"]) not in [nil, []]
    end)
    |> Map.new()
  end

  @doc """
  The people the evidence journeys' worlds bind, as `%{binding => {kind, name}}` with string
  keys and values, and the packs they name. Raises when two journeys bind one name to two
  people, or bind no administrator or two.
  """
  @spec spec() :: %{bind: %{String.t() => {String.t(), String.t()}}, packs: [String.t()]}
  def spec, do: spec(journeys())

  @doc false
  def spec(journeys) do
    worlds = for {_id, %{ir: %{"world" => %{} = world}}} <- journeys, do: world

    bind =
      Enum.reduce(worlds, %{}, fn world, acc ->
        Enum.reduce(world["bind"], acc, fn {binding, [kind, name]}, acc ->
          put_binding(acc, binding, {kind, name})
        end)
      end)

    case for({_binding, {"tenant_admin", name}} <- bind, uniq: true, do: name) do
      [_admin] -> :ok
      names -> raise ArgumentError, "the journeys bind #{length(names)} administrators, not one"
    end

    %{bind: bind, packs: worlds |> Enum.flat_map(&(&1["packs"] || [])) |> Enum.uniq()}
  end

  defp put_binding(bind, binding, person) do
    case Map.fetch(bind, binding) do
      :error ->
        Map.put(bind, binding, person)

      {:ok, ^person} ->
        bind

      {:ok, other} ->
        raise ArgumentError,
              "the journeys bind #{binding} as both #{inspect(other)} and #{inspect(person)}"
    end
  end

  @doc """
  The account each binding of `ir`'s world names in `tenant`, as `%{binding => user}`, or
  `{:error, reason}` naming the first that is not there.
  """
  @spec bound(map(), Ash.UUID.t()) :: {:ok, %{String.t() => User.t()}} | {:error, String.t()}
  def bound(ir, tenant) do
    Enum.reduce_while(get_in(ir, ["world", "bind"]) || %{}, {:ok, %{}}, fn
      {binding, [_kind, name]}, {:ok, acc} ->
        case person(email(name), tenant) do
          nil ->
            {:halt,
             {:error,
              "the operated tenant has no #{email(name)} for #{binding}; run " <>
                "mix ash_enterprise.journeys.operated.prepare"}}

          user ->
            {:cont, {:ok, Map.put(acc, binding, user)}}
        end
    end)
  end

  @doc "The binding name of `ir`'s administrator (`{:tenant_admin, name}`), or `nil`."
  @spec admin_binding(map()) :: String.t() | nil
  def admin_binding(ir) do
    Enum.find_value(get_in(ir, ["world", "bind"]) || %{}, fn
      {binding, ["tenant_admin", _name]} -> binding
      _other -> nil
    end)
  end

  @doc """
  Prepares the operated tenant (see the moduledoc) and writes the credentials file at
  `path`. Returns `%{organization: organization, changed: [what]}`; `changed` is empty when
  nothing was missing.
  """
  @spec prepare!(Path.t()) :: %{organization: Organization.t(), changed: [String.t()]}
  def prepare!(path) do
    %{bind: bind, packs: packs} = spec()
    [admin_name] = for {_binding, {"tenant_admin", name}} <- bind, uniq: true, do: name
    members = Enum.sort(for {_binding, {"member", name}} <- bind, uniq: true, do: name)
    names = [admin_name | members]
    organization = find()
    credentials = read_credentials!(path, organization)

    refuse_foreign_people!(Enum.map(names, &email/1), organization)

    passwords =
      Map.new(names, fn name ->
        {name, kept_password(credentials, email(name)) || password()}
      end)

    {organization, changed} = organization!(organization, admin_name, passwords[admin_name])

    tenant = organization.id
    root = DemoData.root_business_unit!(tenant, SystemActor.seed())
    admin = person(email(admin_name), tenant) || raise_missing_admin!(admin_name)

    changed =
      changed ++
        Enum.flat_map(members, &member!(&1, passwords[&1], root, tenant)) ++
        Enum.flat_map(packs, &pack!(&1, admin, root, tenant))

    {key, changed} = key!(admin, credentials["key"], changed)

    file = %{
      "key" => key,
      "personas" =>
        Map.new(bind, fn {binding, {_kind, name}} ->
          {binding, %{"email" => email(name), "password" => passwords[name]}}
        end)
    }

    if file != credentials, do: write_credentials!(path, file)
    %{organization: organization, changed: changed}
  end

  defp organization!(nil, admin_name, password) do
    seeded =
      Seeder.seed_tenant(
        name: @name,
        unique_name: @slug,
        email: email(admin_name),
        password: password
      )

    {seeded.organization, ["the organization #{@slug}, with #{email(admin_name)}"]}
  end

  defp organization!(organization, _admin_name, _password), do: {organization, []}

  defp key!(admin, kept, changed) do
    case live_key(admin, kept) do
      {:ok, key} -> {key, changed}
      :none -> {issue_key!(admin), changed ++ ["an API key for #{admin.email}"]}
    end
  end

  # The file names each persona by its binding; a person is found in it by their address.
  defp kept_password(credentials, email) do
    Enum.find_value(credentials["personas"] || %{}, fn
      {_binding, %{"email" => ^email, "password" => password}} when is_binary(password) ->
        password

      _other ->
        nil
    end)
  end

  defp raise_missing_admin!(name),
    do:
      raise(
        ArgumentError,
        "the #{@slug} tenant exists but #{email(name)} is not its person; it was not made " <>
          "by this task, which does not repair it"
      )

  # An address already living in another tenant is never taken from it.
  defp refuse_foreign_people!(emails, organization) do
    for user <- User |> Ash.Query.filter(email in ^emails) |> Ash.read!(authorize?: false),
        not lives_in?(user, organization) do
      raise ArgumentError,
            "#{user.email} already belongs to another tenant, and the operated tenant does " <>
              "not move people"
    end

    :ok
  end

  defp lives_in?(%{owning_business_unit_id: nil}, _organization), do: true
  defp lives_in?(_user, nil), do: false

  defp lives_in?(user, organization) do
    BusinessUnit
    |> Ash.Query.filter(id == ^user.owning_business_unit_id)
    |> Ash.exists?(tenant: organization.id, authorize?: false)
  end

  defp person(email, tenant) do
    User
    |> Ash.Query.filter(email == ^email)
    |> Ash.read_one!(authorize?: false)
    |> case do
      %User{owning_business_unit_id: unit} = user when is_binary(unit) ->
        if lives_in?(user, %{id: tenant}), do: Map.put(user, :organization_id, tenant)

      _other ->
        nil
    end
  end

  defp member!(name, password, root, tenant) do
    case person(email(name), tenant) do
      nil ->
        user =
          User
          |> Ash.Query.filter(email == ^email(name))
          |> Ash.read_one!(authorize?: false)

        (user || Seeder.provision_user!(email(name), password))
        |> Ash.Changeset.for_update(
          :assign_to_business_unit,
          %{owning_business_unit_id: root.id},
          authorize?: false
        )
        |> Ash.update!()

        ["#{email(name)}, a member"]

      _user ->
        []
    end
  end

  # Installing a pack again installs nothing (`AshEnterprise.Bpmn.Packs`): each key it
  # ships answers `:existing`.
  defp pack!(pack, admin, root, tenant) do
    installed = World.install_drafts!(pack, admin, tenant)

    new =
      for {key, outcome} <- Map.merge(installed.processes, installed.recipes),
          outcome != :existing,
          do: key

    runner? = runner?(pack, root, tenant)
    :ok = World.grant_runner!(pack, admin, root, tenant)

    if(new == [], do: [], else: ["pack #{pack} as drafts (#{Enum.join(Enum.sort(new), ", ")})"]) ++
      if(runner?, do: [], else: ["the recipe runner's role for #{pack}"])
  end

  defp runner?(pack, root, tenant) do
    AshEnterprise.Security.AutomationRole
    |> Ash.Query.filter(
      principal == :recipe_runner and scoping_business_unit_id == ^root.id and
        role.name == ^"Recipe runner (#{pack})"
    )
    |> Ash.exists?(authorize?: false, tenant: tenant)
  end

  # The key the file holds, while it signs in the administrator and has more than
  # `@rotation_days` days left; `:none` otherwise.
  defp live_key(_admin, key) when not is_binary(key), do: :none

  defp live_key(admin, key) do
    horizon = DateTime.add(DateTime.utc_now(), @rotation_days * 86_400)

    signed_in =
      User
      |> Ash.Query.for_read(:sign_in_with_api_key, %{api_key: key})
      |> Ash.read_one(authorize?: false)

    lasting? =
      ApiKey
      |> Ash.Query.filter(user_id == ^admin.id and name == ^@key_name and expires_at > ^horizon)
      |> Ash.exists?(authorize?: false)

    case signed_in do
      {:ok, %User{id: id}} when id == admin.id and lasting? -> {:ok, key}
      _other -> :none
    end
  end

  # A new key, for as long as a key may live less a minute; the operated keys it replaces
  # are revoked.
  defp issue_key!(admin) do
    old =
      ApiKey
      |> Ash.Query.filter(user_id == ^admin.id and name == ^@key_name)
      |> Ash.read!(authorize?: false)

    expires_at = DateTime.add(DateTime.utc_now(), ApiKey.max_lifetime_days() * 86_400 - 60)

    key =
      ApiKey
      |> Ash.Changeset.for_create(
        :issue,
        %{user_id: admin.id, name: @key_name, expires_at: expires_at},
        authorize?: false
      )
      |> Ash.create!()

    Enum.each(old, &Ash.destroy!(&1, authorize?: false))
    key.__metadata__.plaintext_api_key
  end

  # The path is the operator's `--credentials` argument, never request input.
  @sobelow_skip ["Traversal.FileModule"]
  defp read_credentials!(path, organization) do
    case File.read(path) do
      {:ok, bytes} ->
        case Jason.decode(bytes) do
          {:ok, %{} = credentials} -> credentials
          _other -> raise ArgumentError, "#{path} does not hold a JSON object"
        end

      {:error, :enoent} when organization == nil ->
        %{}

      {:error, :enoent} ->
        raise ArgumentError,
              "the #{@slug} tenant is prepared, but its credentials file #{path} does not " <>
                "exist; it is the only copy of the runner's key and the personas' passwords, " <>
                "so restore it rather than prepare again"

      {:error, reason} ->
        raise ArgumentError, "#{path} cannot be read (#{:file.format_error(reason)})"
    end
  end

  @sobelow_skip ["Traversal.FileModule"]
  defp write_credentials!(path, credentials) do
    File.mkdir_p!(Path.dirname(path))
    File.touch!(path)
    File.chmod!(path, 0o600)
    File.write!(path, Jason.encode!(credentials, pretty: true))
  end

  defp password, do: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
end
