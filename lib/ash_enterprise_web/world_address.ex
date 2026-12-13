defmodule AshEnterpriseWeb.WorldAddress do
  @moduledoc """
  What a page answers when its address names a world (`?world=<ref>`, `AshEnterprise.Worlds`)
  that it cannot show: that it only shows the live records, and none of them.

  A surface page that reads worlds (`worlds: true`, the registry's `worlds`) is let through and
  opens the world itself. Every other address of the browser pipeline is answered here: the
  launcher, the designers, the assistant, the hand-written pages and the redirects would
  each ignore the parameter and show live records under the address of a scenario.
  `AshA2ui.LiveRenderer` refuses for the pages that are its own; this covers those that
  are not, and what a page of its own shows beside its surface.

  As a plug it answers a request. `refuse_live/2` is for `AshEnterpriseWeb.SurfaceDoor`, which sees
  a navigation that makes no request: it sends the browser to the launcher under the same
  ref, which is a request, and is answered here.
  """

  # GAP: refusing a world on a page that is not a renderer (lukegalea/ash_a2ui#272)
  use AshEnterpriseWeb, :html

  @behaviour Plug

  alias AshA2ui.World

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = Plug.Conn.fetch_query_params(conn)

    if live?(conn.query_params) or shows_worlds?(route_view(conn)) do
      conn
    else
      conn
      |> Plug.Conn.put_status(:not_found)
      |> Phoenix.Controller.put_view(html: __MODULE__)
      |> Phoenix.Controller.render(:refused, address: World.put_param(address(conn), nil))
      |> Plug.Conn.halt()
    end
  end

  @doc """
  Where a LiveView mounted at an address with a world it cannot show is sent, or `nil` when
  there is nothing to refuse.
  """
  @spec refuse_live(module(), map() | :not_mounted_at_router) :: String.t() | nil
  def refuse_live(view, %{"world" => ref} = params) do
    unless live?(params) or shows_worlds?(view),
      do: World.put_param(~p"/app", if(is_binary(ref), do: ref, else: "unreadable"))
  end

  def refuse_live(_view, _params), do: nil

  defp live?(params), do: World.from_params(params) == nil

  defp shows_worlds?(nil), do: false

  defp shows_worlds?(view) do
    Code.ensure_loaded?(view) and function_exported?(view, :__ash_a2ui_config__, 0) and
      view.__ash_a2ui_config__().worlds
  end

  defp route_view(conn) do
    case Phoenix.Router.route_info(
           conn.private.phoenix_router,
           conn.method,
           conn.request_path,
           conn.host
         ) do
      %{phoenix_live_view: {view, _action, _opts, _session}} -> view
      _controller_or_none -> nil
    end
  end

  defp address(%{query_string: ""} = conn), do: conn.request_path
  defp address(conn), do: conn.request_path <> "?" <> conn.query_string

  def refused(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div id="world-refused" class="space-y-4">
        <h1 class="font-display text-2xl">{gettext("No records are shown")}</h1>
        <p>
          {gettext(
            "This page only shows the live records, and its address asks for those of a scenario."
          )}
        </p>
        <.button href={@address} id="world-refused-live" variant="primary">
          {gettext("Show the live records")}
        </.button>
      </div>
    </Layouts.app>
    """
  end
end
