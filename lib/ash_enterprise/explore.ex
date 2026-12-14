defmodule AshEnterprise.Explore do
  @moduledoc """
  Finding records of any type a person may read, from one page (`/app/explore`, behind the
  `ont_explore` flag).

  ## Which types

  The types come from the generated overlay of this build (`AshOntology.Overlay`), never
  from the address. One is explorable when it is a platform resource
  (`AshEnterprise.Platform.Resource`) with a table, a tenant and a primary read that needs
  nothing from its caller. The platform base is what brings the grants, the tenant boundary, the
  hidden columns and the soft delete, so a resource without it (the compliance package's, a
  token, an event log, a legacy view) is not offered, and neither is one this build does
  not compile.

  The tenant has to be the read's own, kept by Ash and not by a policy
  (`multitenancy`). Some platform resources hold every organization's rows in one table and
  are safe because nothing leads to them: an API key, a model call, a break-glass session.
  An administrator holds a grant on most of them, and this page would be the way in.

  Of those, a person is offered the ones they may read and whose own page, when they have
  one, has a door that is open to them (`AshEnterprise.Surfaces.shown_to?/2`): a few
  resources ask for a grant only at a door. They may read a type when its policies leave
  them any row it could hold. `Ash.can?/3` is not that question: a read that a policy
  filters is allowed whatever the filter, and to someone with no grant the filter is
  `false`. So the policies are asked for their filter, which comes from the precomputed
  grants and queries nothing, and a type whose filter is `false` is not offered.

  A type that is not offered is absent. It is not drawn greyed, and its address answers as
  one that names nothing does.

  ## What a type's page asks

  `AshEnterprise.Explore.Columns` picks the columns and says which of them the reader may
  filter, range, sort and search by; `AshEnterprise.Explore.Page` composes the page. Every
  read is the type's own primary read, as the reader, in their tenant, under its policies.
  """

  use Ash.Domain, otp_app: :ash_enterprise

  alias Ash.Resource.Info
  alias AshEnterprise.Explore.{Page, Question, SavedSet, Type}
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshOntology.Overlay

  resources do
    # No table: the types a person may read are computed for them from the overlay.
    resource Type do
      define :list_types, action: :read
    end

    resource SavedSet do
      define :save_set, action: :save
      define :list_sets, action: :read
      define :get_set, action: :read, get_by: [:id]
      define :forget_set, action: :forget, args: [:set_id]
    end
  end

  @typedoc "One explorable type: its resource, and the name an address gives it."
  @type explorable :: %{key: String.t(), resource: Ash.Resource.t(), domain: module()}

  @doc "The types `actor` may explore, by key. `[]` for a person in no organization."
  @spec types(term()) :: [explorable()]
  def types(actor), do: Enum.filter(all(), &offered?(&1, actor))

  @doc """
  The type `key` names, when `actor` may explore it. A key that names no type and one that
  names a type they may not read answer the same.
  """
  @spec fetch(String.t() | term(), term()) :: {:ok, explorable()} | :error
  def fetch(key, actor) when is_binary(key) do
    with %{} = entry <- Enum.find(Overlay.resources(), &(&1.module == key)),
         [type] <- explorable(entry),
         true <- offered?(type, actor) do
      {:ok, type}
    else
      _no_type_of_theirs -> :error
    end
  end

  def fetch(_key, _actor), do: :error

  @doc """
  The address that opens `set` for `actor`: its type and, for a dynamic set, its question as
  they may ask it. `{:error, :withheld}` when it asks about something they may not, and
  `:error` when they may not explore its type.
  """
  @spec address(SavedSet.t(), term()) :: {:ok, String.t()} | {:error, :withheld} | :error
  def address(%SavedSet{} = set, actor) do
    with {:ok, type} <- fetch(set.type, actor),
         {:ok, question} <- askable(set, type, actor) do
      held = %{"set" => set.id, "type" => set.type}
      held = if question == %{}, do: held, else: Map.put(held, "q", question)
      {:ok, Page.path() <> "?" <> Plug.Conn.Query.encode(held)}
    end
  end

  defp askable(%{kind: :static}, _type, _actor), do: {:ok, %{}}

  defp askable(%{question: question}, type, actor) do
    %{surface: surface} = Page.build!(type, actor, asked: Question.asked(question))
    with :error <- Question.ask(surface, question), do: {:error, :withheld}
  end

  @doc "Every type of this build that could be explored, whoever asks."
  @spec all() :: [explorable()]
  def all, do: Enum.flat_map(Overlay.resources(), &explorable/1)

  defp explorable(%{module: module, relation: relation}) do
    for {:ok, resource} <- [compiled(module)],
        not is_nil(relation),
        explorable?(resource),
        do: %{key: module, resource: resource, domain: Info.domain(resource)}
  end

  # The overlay can name a module of another build: it is not offered.
  defp compiled(module) do
    {:ok, Overlay.resource!(module)}
  rescue
    ArgumentError -> :error
  end

  defp explorable?(resource) do
    Spark.Dsl.is?(resource, Ash.Resource) and
      AshPlatform.SystemAttributes in Spark.extensions(resource) and
      Ash.Policy.Authorizer in Info.authorizers(resource) and
      Info.data_layer(resource) == AshPostgres.DataLayer and
      Info.primary_key(resource) == [:id] and
      kept_to_tenant?(resource, Info.primary_action(resource, :read)) and
      asks_nothing?(Info.primary_action(resource, :read))
  end

  defp kept_to_tenant?(_resource, nil), do: false

  defp kept_to_tenant?(resource, read),
    do:
      Info.multitenancy_strategy(resource) == :attribute and
        Map.get(read, :multitenancy) in [nil, :enforce]

  defp asks_nothing?(read), do: Enum.all?(read.arguments, &(&1.allow_nil? or &1.default != nil))

  # Anything that goes wrong while asking leaves the type out.
  defp offered?(_type, nil), do: false

  defp offered?(%{resource: resource}, actor) do
    tenant = ActorContext.tenant(actor)

    not is_nil(tenant) and may_read?(resource, actor, tenant) and
      Surfaces.shown_to?(resource, actor)
  rescue
    _error -> false
  end

  defp may_read?(resource, actor, tenant) do
    read = Info.primary_action!(resource, :read).name
    query = Ash.Query.for_read(resource, read, %{}, actor: actor, tenant: tenant)

    case Ash.can(query, actor, tenant: tenant, alter_source?: true, run_queries?: false) do
      {:ok, true, %{filter: %Ash.Filter{expression: false}}} -> false
      {:ok, true, %Ash.Query{}} -> true
      _refused -> false
    end
  end
end
