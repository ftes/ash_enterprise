defmodule AshEnterprise.Security.TenantReadsTest do
  @moduledoc """
  What stops a reader of one tenant from reading another's row is something on the read,
  for every surface and every stored resource, or the resource is listed here with the
  reason it needs nothing.

  A door and a grant are not such a thing: they say whether someone may look, not at
  whose. So each read is authorized here, without being run, three times: as one tenant's
  administrator, who holds every grant a tenant's role can hold, in their tenant; as the
  same person on a call that names no tenant; and as a person of no organization, whose
  calls never name one. (What only the platform operator may be granted,
  `AshEnterprise.Security.Privilege.operator_only?/1`, reaches none of them.) Each time it
  is kept to the reader when:

    * the call names a tenant, the resource is multitenant by attribute and the action
      enforces it, so the data layer filters by it, or
    * what its policies leave of the query names the tenant, or the reader themself, or
    * its policies leave nothing, whatever is granted.

  Anything else is open, and an open read fails the test until its rows are scoped or the
  resource is added to `@open` by someone who can say why another tenant's reader may see
  it. The list holds no guesses about column names: a resource that keeps its tenant in a
  column nobody filters by is open like any other.

  It does not check that the filter is the right one; `own_tenant_row_test.exs` and
  `compliance_tenancy_test.exs` read two tenants' rows for that. Nor does it see a read
  made with `authorize?: false`, or what a computed resource reads on the way.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [actor: 1, tenant!: 1]

  alias AshEnterprise.Surfaces

  # Every open read, by why it may be. An entry is a resource, or one read of it.
  @open [
    {"The same for everyone: no row is about a tenant.",
     [
       AshEnterprise.Quality.JourneyRun,
       AshEnterprise.Reference.LanguageLocale,
       AshEnterprise.Reference.TimeZoneDefinition,
       AshEnterprise.Security.Privilege,
       AshOntology.Type
     ]},
    {"Holds no rows: each is worked out for the request, from reads made as the reader.",
     [
       AshA2ui.Receipt.Address,
       AshEnterprise.Attention.Item,
       AshEnterprise.Documents.PaperQuestion,
       AshEnterprise.Execution.MissionReading,
       AshEnterprise.Explore.Type,
       AshEnterprise.Lineage.Window,
       AshEnterprise.SystemOne.FactLineage
     ]},
    {"Filtered to statements about a person the reader can read, which Person's own policy " <>
       "decides when the read runs.", [AshEnterprise.Mdm.AttributeAssertion]},
    {"Answers across tenants on purpose: whether a table's content is certified, with every " <>
       "other field refused.",
     [{AshEnterprise.SystemOne.BandTableCertification, :for_definition}]}
  ]

  # Open too, and bookkeeping that machinery reads. A tenant's administrator holds a grant
  # on most of these, so what keeps them in is that there is no way to them: no page, tool
  # or API reads one, which a test below holds them to. Before one gets a way in, its read
  # is scoped.
  @unreached [
    AshEnterprise.AI.ModelCall,
    AshEnterprise.Accounts.ApiKey,
    AshEnterprise.Accounts.SignInLockout,
    AshEnterprise.Accounts.UserIdentity,
    AshEnterprise.Audit.ArchiveRun,
    AshEnterprise.Audit.ExportCursor,
    AshEnterprise.Integration.ProjectionCursor,
    AshEnterprise.Integration.Slack.ConversationCursor,
    AshEnterprise.Integration.Slack.KnownMember,
    AshEnterprise.Legacy.Twins.Companies,
    AshEnterprise.Legacy.Twins.Users,
    AshEnterprise.Security.BreakGlassSession,
    AshEnterprise.SystemOne.StandingHead,
    AshEvents.Projections.Checkpoint,
    AshEvents.Projections.DeadLetter,
    AshEvents.Projections.Registry
  ]

  defmodule Unscoped do
    @moduledoc false
    use Ash.Resource,
      domain: AshEnterprise.Security.TenantReadsTest.Domain,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer]

    attributes do
      uuid_primary_key :id
      attribute :organization_id, :uuid, public?: true
    end

    actions do
      defaults [:read]
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource Unscoped
    end
  end

  setup do
    reader = tenant!([])

    stranger =
      AshEnterprise.Accounts.User
      |> Ash.Changeset.for_create(
        :register_with_password,
        %{
          email: "no-org-#{System.unique_integer([:positive])}@example.com",
          password: "password1234",
          password_confirmation: "password1234"
        },
        authorize?: false
      )
      |> Ash.create!()

    %{
      calls: [
        %{actor: reader.actor, tenant: reader.tenant, theirs: [reader.tenant, reader.user.id]},
        %{actor: reader.actor, tenant: nil, theirs: [reader.tenant, reader.user.id]},
        %{actor: actor(stranger), tenant: nil, theirs: [stranger.id]}
      ]
    }
  end

  test "every read behind a surface is kept to the reader's tenant, or is listed", ctx do
    open =
      for surface <- Surfaces.all(),
          {resource, action} <- reads(surface),
          open?(resource, action, ctx.calls),
          not listed?(resource, action),
          uniq: true,
          do: {surface.key, resource, action}

    assert open == [], message(open)
  end

  test "every read of every stored resource is kept to the reader's tenant, or is listed", ctx do
    open =
      for {resource, action} <- open_stored(ctx.calls),
          not listed?(resource, action),
          do: {resource, action}

    assert open == [], message(open)
  end

  # Explore composes a page for any of its types, so each is as reachable as a surface's.
  test "every type Explore can offer is kept to the reader's tenant", %{calls: [call | _]} do
    types = AshEnterprise.Explore.all()
    assert length(types) > 100

    open =
      for %{resource: resource} <- types,
          action = primary(resource),
          not tenanted?(resource, Ash.Resource.Info.action(resource, action), call),
          do: {resource, action}

    assert open == [], message(open)
  end

  test "what is open because nothing reaches it has no page, tool or API" do
    domains = Application.fetch_env!(:ash_enterprise, :ash_domains)

    reached =
      for(surface <- Surfaces.all(), {resource, _read} <- reads(surface), do: resource) ++
        for(%{resource: resource} <- AshEnterprise.Explore.all(), do: resource) ++
        for(domain <- domains, tool <- AshAi.Info.tools(domain), do: tool.resource) ++
        for domain <- domains,
            resource <- Ash.Domain.Info.resources(domain),
            AshGraphql.Resource.Info.queries(resource, domains) != [] or
              AshJsonApi.Resource.Info.routes(resource, domains) != [],
            do: resource

    # The three ways are found at all.
    for resource <- [
          AshEnterprise.Accounts.User,
          AshEnterprise.Accounts.Organization,
          AshCompliance.Resources.Finding
        ] do
      assert resource in reached
    end

    assert Enum.filter(@unreached, &(&1 in reached)) == []
  end

  test "nothing is listed that is not open", ctx do
    open =
      open_stored(ctx.calls) ++
        for surface <- Surfaces.all(),
            {resource, action} <- reads(surface),
            open?(resource, action, ctx.calls),
            do: {resource, action}

    stale =
      for {_why, entries} <- [{"unreached", @unreached} | @open],
          entry <- entries,
          not Enum.any?(open, fn {resource, action} -> entry in [resource, {resource, action}] end),
          do: entry

    assert stale == []
  end

  test "a resource with an organization column and no scope is open", ctx do
    assert open?(Unscoped, :read, ctx.calls)
  end

  defp message(open),
    do:
      "open to every tenant's readers: #{inspect(open, pretty: true, limit: :infinity)}\n" <>
        "Scope the read (multitenancy or a policy), or list the resource in @open and say why."

  defp listed?(resource, action) do
    resource in @unreached or
      Enum.any?(@open, fn {_why, entries} ->
        resource in entries or {resource, action} in entries
      end)
  end

  defp open_stored(calls) do
    for domain <- Application.fetch_env!(:ash_enterprise, :ash_domains),
        resource <- Ash.Domain.Info.resources(domain),
        Ash.DataLayer.data_layer(resource) != Ash.DataLayer.Simple,
        %{type: :read, name: action} <- Ash.Resource.Info.actions(resource),
        open?(resource, action, calls),
        uniq: true,
        do: {resource, action}
  end

  # The surface's own resource, and whatever its UI reads: its tables, its contexts and
  # their pickers, its select fields. Found by shape, so a part added to ash_a2ui later is
  # followed too.
  defp reads(surface) do
    own = if surface.resource, do: [{surface.resource, primary(surface.resource)}], else: []

    parts =
      for ui <- Enum.uniq([surface.ui, Surfaces.acp_ui(surface)]),
          ui != nil,
          read <- walk(AshA2ui.ResolvedView.resolve(ui, [])),
          do: read

    Enum.uniq(own ++ parts)
  end

  defp walk(%{} = part) do
    own =
      with resource when is_atom(resource) and resource != nil <- Map.get(part, :resource),
           true <- Spark.Dsl.is?(resource, Ash.Resource) do
        [{resource, Map.get(part, :read_action) || primary(resource)}]
      else
        _none -> []
      end

    own ++ (part |> plain() |> Map.values() |> Enum.flat_map(&walk/1))
  end

  defp walk(list) when is_list(list), do: Enum.flat_map(list, &walk/1)
  defp walk(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> walk()
  defp walk(_leaf), do: []

  defp plain(%_{} = struct), do: Map.from_struct(struct)
  defp plain(map), do: map

  defp primary(resource) do
    case Ash.Resource.Info.primary_action(resource, :read) do
      %{name: name} -> name
      nil -> nil
    end
  end

  defp open?(_resource, nil, _calls), do: false
  defp open?(resource, action, calls), do: Enum.any?(calls, &open_on?(resource, action, &1))

  defp open_on?(resource, action, call) do
    not tenanted?(resource, Ash.Resource.Info.action(resource, action), call) and
      case authorized(resource, action, call) do
        :nothing -> false
        {:rows, filter} -> not String.contains?(filter, call.theirs)
      end
  end

  defp tenanted?(_resource, _action, %{tenant: nil}), do: false

  defp tenanted?(resource, action, _call) do
    Ash.Resource.Info.multitenancy_strategy(resource) == :attribute and
      Map.get(action, :multitenancy) in [nil, :enforce]
  end

  # What the policies leave of the read, not run. A required argument is left out, so the
  # query's own errors are dropped: only its filter matters here.
  defp authorized(resource, action, %{actor: actor, tenant: tenant}) do
    query = %{built(resource, action, actor, tenant) | errors: [], valid?: true}

    case Ash.can(query, actor,
           alter_source?: true,
           return_forbidden_error?: false,
           run_queries?: false
         ) do
      {:ok, true, %{filter: %{expression: false}}} ->
        :nothing

      {:ok, true, query} ->
        {:rows, inspect(query.filter, limit: :infinity, printable_limit: :infinity)}

      {:ok, false} ->
        :nothing

      {:ok, false, _reason} ->
        :nothing

      _undecided ->
        {:rows, ""}
    end
  end

  # A preparation may be unable to run without the caller's arguments. Then the action's
  # policies are asked about the read without it: what it would have added is not known, so
  # it is not counted on.
  defp built(resource, action, actor, tenant) do
    Ash.Query.for_read(resource, action, %{}, actor: actor, tenant: tenant)
  rescue
    _error ->
      %{
        Ash.Query.new(resource)
        | action: Ash.Resource.Info.action(resource, action),
          __validated_for_action__: action,
          tenant: tenant,
          to_tenant: tenant
      }
  end
end
