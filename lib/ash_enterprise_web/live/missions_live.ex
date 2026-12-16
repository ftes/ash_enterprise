defmodule AshEnterpriseWeb.MissionsLive do
  @moduledoc """
  `/app/missions`: the missions a person may read, and `/app/missions/:id`: one of them
  (ADR 0089), behind the `ont_missions` flag. Without it both addresses answer 404
  (`AshEnterpriseWeb.SurfaceDoor`).

  A `renderer: :specialist` because the surface depends on the address: the list is
  `AshEnterpriseWeb.A2ui.MissionsUI`, and a mission is `AshEnterpriseWeb.A2ui.MissionUI` with
  the id of the address as its selection. Everything else is `AshA2ui.LiveRenderer`'s.

  A mission that is not there and one the reader may not read get one answer.

  The page of a mission follows its run: each step the run takes prompts the renderer's
  refresh, which reads everything again as the person is now. The message carries nothing
  that is shown. A run started while the page is open is followed from the next visit.
  """

  use AshA2ui.LiveRenderer,
    action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
    locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
    gettext_backend: {AshEnterpriseWeb.Gettext, "ash_a2ui"},
    ui: AshEnterpriseWeb.A2ui.MissionsUI,
    actor_fn: &AshEnterpriseWeb.SurfaceLive.actor/1,
    tenant_fn: &AshEnterpriseWeb.SurfaceLive.tenant/1

  use AshEnterpriseWeb, :verified_routes
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshA2ui.LiveRenderer
  alias AshEnterprise.Execution.Missions.{Board, Words}
  alias AshEnterpriseWeb.A2ui.MissionUI
  alias AshEnterpriseWeb.A2uiLive.Chrome
  alias AshEnterpriseWeb.{Layouts, LiveUserAuth, SurfaceLive}

  @impl true
  def mount(%{"id" => id} = params, session, socket) do
    case Board.one(id, actor: SurfaceLive.actor(socket), tenant: SurfaceLive.tenant(socket)) do
      {:ok, %{mission: mission, seen: seen}} ->
        socket =
          assign(socket, followed: followed(seen), page_title: Words.said(mission.goal_item))

        params = Map.put(params, "ctx", %{"mission" => mission.id})
        LiveRenderer.mount(config(socket), params, session, socket)

      {:error, _not_there_or_not_theirs} ->
        {:ok,
         socket
         |> put_flash(:error, gettext("That mission was not found, or you may not read it."))
         |> push_navigate(to: ~p"/app/missions")}
    end
  end

  def mount(params, session, socket),
    do: LiveRenderer.mount(config(socket), params, session, socket)

  @impl true
  def handle_event("a2ui:message", message, socket),
    do: LiveRenderer.handle_message(config(socket), message, socket)

  def handle_event("a2ui:open_surface", args, socket),
    do: LiveRenderer.handle_open_surface(config(socket), args, socket)

  def handle_event(_other, _params, socket), do: {:noreply, socket}

  @impl true
  # A refresh is not an event, so nobody has rebuilt the grants yet.
  def handle_info({:ash_a2ui, :refresh} = message, socket) do
    socket = LiveUserAuth.refresh_actor_context(socket)
    socket = assign(socket, ash_a2ui_actor: SurfaceLive.actor(socket))
    LiveRenderer.handle_notification(config(socket), message, socket)
  end

  def handle_info(message, socket),
    do: LiveRenderer.handle_notification(config(socket), message, socket)

  @impl true
  def handle_async(key, result, socket),
    do: LiveRenderer.handle_async(config(socket), key, result, socket)

  # The run a mission's page follows, when the reader may see it.
  defp followed({:run, run, _evidence}), do: ["agent_runs:#{run.id}"]
  defp followed(_no_run_to_see), do: []

  defp config(%{assigns: %{followed: topics}}) do
    live =
      LiveRenderer.build_config(
        ui: MissionUI,
        pubsub: [module: AshEnterprise.PubSub, topics: topics]
      )

    Map.merge(__ash_a2ui_config__(), Map.take(live, [:ui, :pubsub]))
  end

  # The list's page heading is the host's (`Chrome.page/1`), so the surface leaves its own out.
  defp config(_list), do: Map.put(__ash_a2ui_config__(), :header, false)

  @impl true
  # A mission's page has a header of its own.
  def render(%{live_action: :show} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
      <AshA2ui.LiveRenderer.surface_container surface="mission" primary />
    </Layouts.app>
    """
  end

  def render(assigns), do: Chrome.page(assigns)
end
