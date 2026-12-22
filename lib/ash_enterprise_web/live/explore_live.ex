defmodule AshEnterpriseWeb.ExploreLive do
  @moduledoc """
  `/app/explore`: the types a person may read, and with `?type=<name>` the records of one
  (`AshEnterprise.Explore`), behind the `ont_explore` flag.

  A `renderer: :specialist` because the surface is not known until the address is read: the
  front is a declared surface (`AshEnterpriseWeb.A2ui.ExploreUI`), and a type's page is
  composed for the reader (`AshEnterprise.Explore.Page`). Everything else is
  `AshA2ui.LiveRenderer`'s, given the surface that fits the address.

  ## Who is reading

  The page is composed again, as the person is now, before every message and every refresh:
  `AshEnterpriseWeb.LiveUserAuth` rebuilds their grants first. A grant or a column taken away
  while the page is open is gone at the next click, and a type they may no longer read sends
  them back to the front. The same answer meets a name that never was a type, so an address
  says nothing about what exists.

  ## Saved sets

  `?set=<id>` alone opens a saved set (`AshEnterprise.Explore.SavedSet`): it is read as the
  reader and sends them to its type with its question, as they may ask it. `?set=` beside a
  `?type=` is a page opened from one, which holds a static set to its records. The set is
  read again with the grants, so one that was forgotten or is no longer shared closes.

  ## The address

  It holds the type and what the reader chose (`?q[...]`): never a value the page showed
  them. Opening it is asking again as whoever opens it, and what they may not ask is
  dropped. `?as_of=` and `?world=` are read as on any page (`AshA2ui`): most types keep no
  earlier versions, and the page says so above the rows, and a type with no rows of a world
  is not opened in one.
  """

  use AshA2ui.LiveRenderer,
    action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
    locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
    gettext_fn: {AshEnterprise.Explore.Labels, :translate},
    ui: AshEnterpriseWeb.A2ui.ExploreUI,
    surfaces: [save: [ui: AshEnterpriseWeb.A2ui.SaveSetUI]],
    inputs_fn: &__MODULE__.exploration/1,
    on_form_submit: &__MODULE__.saved/3,
    query_in_url: true,
    time_travel: true,
    worlds: true,
    actor_fn: &__MODULE__.actor/1,
    tenant_fn: &AshEnterpriseWeb.SurfaceLive.tenant/1

  use Gettext, backend: AshEnterpriseWeb.Gettext

  import AshEnterpriseWeb.StatusComponents, only: [status_message: 1]

  alias AshA2ui.LiveRenderer
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Labels, Page, Question, SavedSet}
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.{Surfaces, Worlds}
  alias AshEnterpriseWeb.A2ui.SaveSetUI
  alias AshEnterpriseWeb.A2uiLive.Chrome
  alias AshEnterpriseWeb.{Layouts, LiveUserAuth, Locale}

  @doc "The renderer's `actor_fn`: the signed-in person, and the language they read in."
  def actor(socket), do: socket.assigns[:current_user]

  @doc """
  What the save form keeps, from the address of the page: the browser sends a name and a
  kind (the renderer's `inputs_fn`).
  """
  def exploration(socket) do
    params = query(socket.assigns[:ash_a2ui_uri])
    %{save: %{type: params["type"], question: Question.new(params["q"])}}
  end

  @doc "Opens the set just saved."
  def saved(%SavedSet{id: id}, :save, socket) do
    socket
    |> put_flash(:info, gettext("Saved."))
    |> push_navigate(to: Page.path() <> "?" <> URI.encode_query(set: id))
  end

  @impl true
  def mount(params, session, socket) do
    with {:ok, explored} <- open(Map.take(params, ["type", "set", "q"]), actor(socket)),
         :ok <- of_the_world(explored, params) do
      socket = assign(socket, explored: explored, page_title: page_title(explored, socket))
      LiveRenderer.mount(config(explored), params, session, socket)
    else
      {:move, address} -> {:ok, push_navigate(socket, to: address, replace: true)}
      refused -> {:ok, turn_back(socket, refused)}
    end
  end

  @impl true
  def handle_params(params, uri, %{assigns: %{explored: explored}} = socket) do
    if Map.take(params, ["type", "set"]) == Map.take(explored.at, ["type", "set"]) do
      LiveRenderer.handle_params(config(explored), params, uri, socket)
    else
      # Another type is another surface, so another mount.
      %URI{path: path, query: query} = URI.parse(uri)
      to = if query, do: path <> "?" <> query, else: path
      {:noreply, push_navigate(socket, to: to, replace: true)}
    end
  end

  @impl true
  def handle_event("a2ui:message", message, socket),
    do: as_now(socket, &LiveRenderer.handle_message(&1, message, &2))

  def handle_event("a2ui:open_surface", args, socket),
    do: LiveRenderer.handle_open_surface(config(socket.assigns.explored), args, socket)

  # One's own only: the action finds it among the person's own sets, as them.
  def handle_event("forget_set", _params, %{assigns: %{explored: %{set: %SavedSet{}}}} = socket) do
    actor = actor(socket)
    tenant = AshEnterpriseWeb.SurfaceLive.tenant(socket)

    with true <- Ash.can?({SavedSet, :forget}, actor, tenant: tenant),
         :ok <- Explore.forget_set(socket.assigns.explored.set.id, actor: actor, tenant: tenant) do
      {:noreply,
       socket |> put_flash(:info, gettext("Forgotten.")) |> push_navigate(to: Page.path())}
    else
      _refused -> {:noreply, put_flash(socket, :error, gettext("It could not be forgotten."))}
    end
  end

  def handle_event(_other, _params, socket), do: {:noreply, socket}

  @impl true
  # A refresh is not an event, so nobody has rebuilt the grants yet.
  def handle_info({:ash_a2ui, :refresh} = message, socket) do
    socket
    |> LiveUserAuth.refresh_actor_context()
    |> as_now(&LiveRenderer.handle_notification(&1, message, &2))
  end

  def handle_info(message, socket),
    do: LiveRenderer.handle_notification(config(socket.assigns.explored), message, socket)

  @impl true
  def handle_async(key, result, socket),
    do: LiveRenderer.handle_async(config(socket.assigns.explored), key, result, socket)

  # --- the surface of the address ---------------------------------------------------------

  # `at` is what the address names: a type, a saved set and what is asked. Neither of the
  # first two is the front.
  defp open(%{"set" => id, "type" => key} = at, actor) do
    case saved_set(id, actor) do
      {:ok, %{type: ^key} = set} -> explore(at, set, actor)
      _another_type_or_none -> :error
    end
  end

  defp open(%{"set" => id}, actor) do
    with {:ok, set} <- saved_set(id, actor),
         {:ok, address} <- Explore.address(set, actor),
         do: {:move, address}
  end

  defp open(%{"type" => _key} = at, actor), do: explore(at, nil, actor)

  defp open(at, _actor),
    do: {:ok, %{at: at, set: nil, title: nil, resource: nil, surface: nil}}

  defp explore(%{"type" => key} = at, set, actor) do
    asked = at["q"] |> Question.new() |> Question.asked()
    only = if set && set.kind == :static, do: set.member_ids

    with {:ok, type} <- Explore.fetch(key, actor) do
      page = Page.build!(type, actor, asked: asked, only: only)
      {:ok, Map.merge(page, %{at: at, set: set, tenant: ActorContext.tenant(actor)})}
    end
  end

  # A set that is not there and one that is not theirs answer the same.
  defp saved_set(id, actor) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, set} <- Explore.get_set(id, actor: actor, tenant: ActorContext.tenant(actor)) do
      {:ok, set}
    else
      _not_found -> :error
    end
  end

  # A type with no rows of a world is not opened in one, as no other page is
  # (`AshEnterpriseWeb.WorldAddress`): live rows would read as the scenario's.
  defp of_the_world(%{resource: resource}, %{"world" => _ref}) when not is_nil(resource) do
    if List.keymember?(Worlds.resources(), resource, 0), do: :ok, else: :live_only
  end

  defp of_the_world(_explored, _params), do: :ok

  defp config(%{resource: nil}), do: %{__ash_a2ui_config__() | surfaces: []}

  defp config(%{surface: surface, resource: resource} = explored) do
    config = %{__ash_a2ui_config__() | ui: surface}
    config = %{config | surfaces: saved_sets(config.surfaces, explored)}

    case Surfaces.topics(resource, explored.tenant) do
      [] -> config
      topics -> %{config | pubsub: pubsub(topics)}
    end
  end

  # Under a type's own page, its saved sets; a page opened from one has none.
  defp saved_sets(surfaces, %{set: nil, at: %{"type" => key}}),
    do: Enum.map(surfaces, &%{&1 | ui: SaveSetUI.of(key)})

  defp saved_sets(_surfaces, _opened_from_a_set), do: []

  defp pubsub(topics),
    do:
      LiveRenderer.build_config(
        ui: nil,
        pubsub: [module: AshEnterprise.PubSub, topics: topics]
      ).pubsub

  # Runs `fun` with the surface and the grants the person has now.
  defp as_now(socket, fun) do
    actor = actor(socket)

    case open(socket.assigns.explored.at, actor) do
      {:ok, explored} ->
        fun.(config(explored), assign(socket, explored: explored, ash_a2ui_actor: actor))

      refused ->
        {:noreply, turn_back(socket, refused)}
    end
  end

  # One answer for a name that is no type and for a type that is not theirs.
  defp turn_back(socket, refused) do
    socket |> put_flash(:error, refusal(refused)) |> push_navigate(to: Page.path())
  end

  defp refusal(:live_only) do
    gettext(
      "This page only shows the live records, and its address asks for those of a scenario."
    )
  end

  defp refusal({:error, :withheld}),
    do: gettext("That saved set asks about something you may not see, so it was not opened.")

  defp refusal(_nothing_there), do: gettext("There is nothing to explore at that address.")

  defp page_title(%{resource: nil}, _socket), do: gettext("Explore")

  defp page_title(%{resource: resource}, socket),
    do: Labels.type(resource, Locale.live_locale(socket))

  # --- the page ---------------------------------------------------------------------------

  @impl true
  def render(%{explored: %{resource: nil}} = assigns), do: Chrome.page(assigns)

  def render(assigns) do
    assigns =
      assign(assigns,
        temporal?: Ash.Resource.Info.temporal?(assigns.explored.resource),
        # An exploration of now: what is kept is asked again in the present.
        savable?:
          is_nil(assigns.explored.set) and is_nil(assigns.ash_a2ui_as_of) and
            is_nil(assigns[:ash_a2ui_world])
      )

    ~H"""
    <Layouts.app flash={@flash} page={assigns[:page]} as_of={@ash_a2ui_as_of} width="max-w-7xl">
      <.status_message :if={@ash_a2ui_as_of} id="explore-as-of" kind={:warning}>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <span :if={@temporal?}>
            {gettext("These records as they were at %{time}. Nothing here can be changed.",
              time: LocalTime.stamp(@ash_a2ui_as_of)
            )}
          </span>
          <span :if={not @temporal?}>
            {gettext(
              "These records keep no earlier versions: they are shown as they are today, not as they were at %{time}. Nothing here can be changed.",
              time: LocalTime.stamp(@ash_a2ui_as_of)
            )}
          </span>
          <.link navigate={now_path(@ash_a2ui_uri)} class="font-heading underline">
            {gettext("Return to now")}
          </.link>
        </div>
      </.status_message>
      <.status_message :if={@explored.set} id="explore-set">
        <div class="flex flex-wrap items-center justify-between gap-3">
          <span :if={@explored.set.kind == :dynamic}>
            {gettext("Opened from the saved set “%{title}”. Its question was asked again, as you.",
              title: @explored.set.title
            )}
          </span>
          <span :if={@explored.set.kind == :static}>
            {gettext(
              "The saved set “%{title}”: of the records found when it was saved, the ones you may read.",
              title: @explored.set.title
            )}
          </span>
          <button
            :if={mine?(@explored.set, @current_user)}
            id="explore-forget-set"
            type="button"
            phx-click="forget_set"
            data-confirm={gettext("Forget this saved set? The records stay as they are.")}
            class="font-heading underline"
          >
            {gettext("Forget this set")}
          </button>
        </div>
      </.status_message>
      <AshA2ui.LiveRenderer.surface_container surface="explore" primary />
      <div :if={@savable?} class="mt-8">
        <AshA2ui.LiveRenderer.surface_container id="explore-save" surface="explore_save" />
      </div>
    </Layouts.app>
    """
  end

  # GAP: a table of another resource than its surface's has no row actions, so a set is
  # forgotten from the page it opens and not from the list (lukegalea/ash_a2ui#176).
  defp mine?(set, %{id: id}), do: set.owner_type == :user and set.owner_id == id

  defp query(uri) when is_binary(uri),
    do: Plug.Conn.Query.decode(URI.parse(uri).query || "")

  defp query(_no_uri), do: %{}

  defp now_path(uri) when is_binary(uri) do
    %URI{path: path, query: query} = URI.parse(uri)
    AshA2ui.AsOf.put_param(if(query, do: "#{path}?#{query}", else: path), nil)
  end

  defp now_path(_no_uri), do: Page.path()
end
