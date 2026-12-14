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
    query_in_url: true,
    time_travel: true,
    worlds: true,
    actor_fn: &__MODULE__.actor/1,
    tenant_fn: &AshEnterpriseWeb.SurfaceLive.tenant/1

  use Gettext, backend: AshEnterpriseWeb.Gettext

  import AshEnterpriseWeb.StatusComponents, only: [status_message: 1]

  alias AshA2ui.LiveRenderer
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Labels, Page}
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.{Surfaces, Worlds}
  alias AshEnterpriseWeb.A2uiLive.Chrome
  alias AshEnterpriseWeb.{Layouts, LiveUserAuth, Locale}

  @doc "The renderer's `actor_fn`: the signed-in person, and the language they read in."
  def actor(socket),
    do: Labels.put_locale(socket.assigns[:current_user], Locale.live_locale(socket))

  @impl true
  def mount(params, session, socket) do
    with {:ok, explored} <- open(params["type"], actor(socket)),
         :ok <- of_the_world(explored, params) do
      socket = assign(socket, explored: explored, page_title: page_title(explored, socket))
      LiveRenderer.mount(config(explored), params, session, socket)
    else
      refused -> {:ok, turn_back(socket, refused)}
    end
  end

  @impl true
  def handle_params(params, uri, socket) do
    if params["type"] == socket.assigns.explored.key do
      LiveRenderer.handle_params(config(socket.assigns.explored), params, uri, socket)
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

  # `key` is the address's `?type=`; nil is the front.
  defp open(nil, _actor), do: {:ok, %{key: nil, title: nil, resource: nil, surface: nil}}

  defp open(key, actor) do
    with {:ok, type} <- Explore.fetch(key, actor),
         do: {:ok, type |> Page.build!(actor) |> Map.put(:key, key)}
  end

  # A type with no rows of a world is not opened in one, as no other page is
  # (`AshEnterpriseWeb.WorldAddress`): live rows would read as the scenario's.
  defp of_the_world(%{resource: resource}, %{"world" => _ref}) when not is_nil(resource) do
    if List.keymember?(Worlds.resources(), resource, 0), do: :ok, else: :live_only
  end

  defp of_the_world(_explored, _params), do: :ok

  defp config(%{key: nil}), do: __ash_a2ui_config__()

  defp config(%{surface: surface, resource: resource}) do
    case Surfaces.topics(resource) do
      [] -> %{__ash_a2ui_config__() | ui: surface}
      topics -> %{__ash_a2ui_config__() | ui: surface, pubsub: pubsub(topics)}
    end
  end

  defp pubsub(topics),
    do:
      LiveRenderer.build_config(
        ui: nil,
        pubsub: [module: AshEnterprise.PubSub, topics: topics]
      ).pubsub

  # Runs `fun` with the surface and the grants the person has now.
  defp as_now(socket, fun) do
    actor = actor(socket)

    case open(socket.assigns.explored.key, actor) do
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

  defp refusal(:error), do: gettext("There is nothing to explore at that address.")

  defp page_title(%{resource: nil}, _socket), do: gettext("Explore")

  defp page_title(%{resource: resource}, socket),
    do: Labels.type(resource, Locale.live_locale(socket))

  # --- the page ---------------------------------------------------------------------------

  @impl true
  def render(%{ash_a2ui_as_of: %DateTime{}, explored: %{resource: resource}} = assigns)
      when not is_nil(resource) do
    assigns = assign(assigns, :temporal?, Ash.Resource.Info.temporal?(resource))

    ~H"""
    <Layouts.app flash={@flash} page={assigns[:page]} as_of={@ash_a2ui_as_of} width="max-w-7xl">
      <.status_message id="explore-as-of" kind={:warning}>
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
      {AshA2ui.LiveRenderer.surface_container(assigns)}
    </Layouts.app>
    """
  end

  def render(assigns), do: Chrome.page(assigns)

  defp now_path(uri) when is_binary(uri) do
    %URI{path: path, query: query} = URI.parse(uri)
    AshA2ui.AsOf.put_param(if(query, do: "#{path}?#{query}", else: path), nil)
  end

  defp now_path(_no_uri), do: Page.path()
end
