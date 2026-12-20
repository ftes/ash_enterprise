defmodule AshEnterpriseWeb.RecordLive do
  @moduledoc """
  `/app/r/:surface/:id`: one page for one record of any type (`AshEnterprise.RecordPage`),
  behind the `ont_record_page` flag. Without the flag the address is the redirect it was
  (`AshEnterpriseWeb.Plugs.RecordPage`).

  Its surfaces are composed for the reader (`AshEnterprise.RecordPage.Page`), so no registry
  entry can hold them, and there is no address without a record to list on the launcher.
  Everything else is `AshA2ui.LiveRenderer`'s.

  ## Who is reading

  The record is opened and the page composed again, as the person is now, before every message
  and every refresh. A grant or a column taken away while the page is open is gone at the next
  click, and a record they may no longer read sends them to the launcher with the one answer
  there is for a record that is not there.

  The record is the address's and nothing else's: `?ctx[record]=` is overwritten, and a message
  that selects another record closes the page.
  """

  use AshA2ui.LiveRenderer,
    action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
    locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
    gettext_fn: {AshEnterprise.Explore.Labels, :translate},
    # Never drawn: every render has the surfaces of `config/1`.
    ui: AshEnterpriseWeb.A2ui.ExploreUI,
    actor_fn: &AshEnterpriseWeb.SurfaceLive.actor/1,
    tenant_fn: &AshEnterpriseWeb.SurfaceLive.tenant/1

  use AshEnterpriseWeb, :verified_routes

  alias AshA2ui.LiveRenderer
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.RecordPage
  alias AshEnterprise.RecordPage.Page
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Records
  alias AshEnterpriseWeb.{Layouts, LiveUserAuth, Locale}

  @impl true
  def mount(%{"surface" => key, "id" => id} = params, session, socket) do
    actor = socket.assigns.current_user

    # A live navigation does not pass the router's plug.
    if RecordPage.on?(actor) do
      case compose(key, id, actor) do
        {:ok, page} ->
          params = Map.put(params, "ctx", %{"record" => page.id})

          socket =
            socket
            |> assign(record_page: page, page_title: page_title(page, socket))
            |> guard_async_results()

          LiveRenderer.mount(config(page, actor), params, session, socket)

        refused ->
          {:ok, turn_back(socket, refused)}
      end
    else
      {:ok, redirect(socket, to: ~p"/app/r/#{key}/#{id}")}
    end
  end

  @impl true
  def handle_event("a2ui:message", message, socket),
    do: as_now(socket, &LiveRenderer.handle_message(&1, message, &2))

  def handle_event("a2ui:open_surface", args, socket),
    do:
      LiveRenderer.handle_open_surface(
        config(socket.assigns.record_page, socket.assigns.current_user),
        args,
        socket
      )

  def handle_event(_other, _params, socket), do: {:noreply, socket}

  @impl true
  # A refresh is not an event, so nobody has rebuilt the grants yet.
  def handle_info({:ash_a2ui, :refresh} = message, socket) do
    socket
    |> LiveUserAuth.refresh_actor_context()
    |> as_now(&LiveRenderer.handle_notification(&1, message, &2))
  end

  def handle_info(:record_guard, socket),
    do: about({:noreply, socket}, socket.assigns.record_page.id)

  def handle_info(message, socket),
    do:
      LiveRenderer.handle_notification(
        config(socket.assigns.record_page, socket.assigns.current_user),
        message,
        socket
      )

  @impl true
  def handle_async(key, result, socket),
    do:
      LiveRenderer.handle_async(
        config(socket.assigns.record_page, socket.assigns.current_user),
        key,
        result,
        socket
      )

  # A browser can ask for any selection it likes, and the renderer applies it when its task lands,
  # not in the event. The renderer takes a task's result in a hook of its own, ahead of this
  # module's callbacks, so this hook (attached first, so it runs first) only asks for the guard
  # (`about/2`) to run once that result has been applied: as the next message.
  defp guard_async_results(socket) do
    attach_hook(socket, :record_guard, :handle_async, fn _key, _result, socket ->
      send(self(), :record_guard)
      {:cont, socket}
    end)
  end

  # --- the page of the address ------------------------------------------------------------

  # `lists` are the related lists the page was opened with: one that empties stays, and
  # says so.
  defp compose(key, id, actor, lists \\ nil) do
    with {:ok, opened} <- RecordPage.open(key, id, actor) do
      related = Page.related!(opened, actor, lists)

      {:ok,
       %{
         address: {key, id},
         id: opened.id,
         resource: opened.resource,
         name: opened.name,
         surface: Page.record!(opened, actor),
         related: related,
         lists: lists || Enum.map(related, &elem(&1, 0))
       }}
    end
  end

  defp config(page, actor) do
    live =
      LiveRenderer.build_config(
        ui: page.surface,
        surfaces: for({name, surface} <- page.related, do: {name, [ui: surface]}),
        pubsub: pubsub(Surfaces.topics(page.resource, ActorContext.tenant(actor)))
      )

    Map.merge(__ash_a2ui_config__(), Map.take(live, [:ui, :surfaces, :pubsub]))
  end

  defp pubsub([]), do: nil
  defp pubsub(topics), do: [module: AshEnterprise.PubSub, topics: topics]

  # Runs `fun` with the page and the grants the person has now.
  defp as_now(%{assigns: %{record_page: page}} = socket, fun) do
    actor = socket.assigns.current_user
    {key, id} = page.address

    with true <- RecordPage.on?(actor),
         {:ok, page} <- compose(key, id, actor, page.lists) do
      config(page, actor)
      |> fun.(assign(socket, record_page: page, ash_a2ui_actor: actor))
      |> about(page.id)
    else
      false -> {:noreply, push_navigate(socket, to: ~p"/app")}
      refused -> {:noreply, turn_back(socket, refused)}
    end
  end

  # A browser can ask for any selection it likes; this page is about one record.
  defp about({:noreply, %{assigns: assigns} = socket}, id) do
    case assigns[:ash_a2ui_context_state] do
      %{"record" => %{"value" => ^id}} -> {:noreply, socket}
      nil -> {:noreply, socket}
      _another -> {:noreply, turn_back(socket, {:error, :not_found})}
    end
  end

  defp turn_back(socket, {:error, {:no_detail, surface}}),
    do: push_navigate(socket, to: surface.path)

  defp turn_back(socket, {:error, error}),
    do: socket |> put_flash(:error, Records.message(error)) |> push_navigate(to: ~p"/app")

  # A name the reader may not see is not in the title either.
  defp page_title(%{name: name, resource: resource}, socket) do
    type = Labels.type(resource, Locale.live_locale(socket))
    if name, do: "#{name} · #{type}", else: type
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
      <AshA2ui.LiveRenderer.surface_container surface="record" primary />
      <div :for={{name, _surface} <- related(assigns)} class="mt-8">
        <AshA2ui.LiveRenderer.surface_container id={"record-#{name}"} surface={"record_#{name}"} />
      </div>
    </Layouts.app>
    """
  end

  defp related(%{record_page: %{related: related}}), do: related
  defp related(_turned_back), do: []
end
