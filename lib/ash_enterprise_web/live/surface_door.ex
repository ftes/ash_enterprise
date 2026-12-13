defmodule AshEnterpriseWeb.SurfaceDoor do
  @moduledoc """
  The web half of the surface doors (`AshEnterprise.Surfaces.Doors`), and the
  one place a LiveView learns which registry surface it is.

  On mount it finds the registry entry for the LiveView being mounted (by
  module and live action), checks its door, and assigns:

    * `:surface` — the `AshEnterprise.Surfaces.Surface`, or `nil` for a page
      that is not a registry surface (the launcher, the helper, the canvas);
    * `:page` — what the app layout needs to draw its chrome:
      `%{surface:, nav:, as_of:, actor:, context:, attention:}`, where `nav` is the registry
      groups the actor may open (the grouped menus), `as_of` is when the page
      loaded (the header's as-of line), `actor` is whom the command palette and
      launcher (`AshEnterpriseWeb.Shell`) list for, and `context` is what the
      context band says: tenant, identity and impersonation
      (`AshEnterpriseWeb.SessionContext`). `attention` is the band's badge: what
      needs the person and how bad the worst of it is
      (`AshEnterpriseWeb.AttentionBadge`), read once the page is connected. Pass it on:
      `<Layouts.app page={assigns[:page]}>`.

    * `:skin` — the skin and default theme of the extension whose page this is
      (`AshEnterprise.Surfaces.skin/1`), which the root layout writes on `<html>`; `nil`
      on every page of this application's own.

  A closed door halts the mount and sends the person to the launcher with a
  flash naming who the surface is for. A closed door that has no route for
  whoever knocked (`AshEnterprise.Surfaces.Doors.closed/2` answers
  `:no_route`) raises `Unrouted`: the page answers 404, as if it were not
  there. Behind an open door the surface still
  reads as the actor; the door decides nothing the policies do not, it only
  explains an empty page before it happens. ACP checks the same predicate
  (`AshEnterprise.Acp.Commands`), so a surface closed here is closed there.

  Before any of it, an address that names a world (`?world=`) this page cannot show is
  refused (`AshEnterpriseWeb.WorldAddress`).

  Runs after `{AshEnterpriseWeb.LiveUserAuth, :live_user_required}`, which
  installs `:current_user` with its precomputed `ActorContext`.
  """

  use AshEnterpriseWeb, :verified_routes

  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Doors
  alias AshEnterpriseWeb.{AttentionBadge, SessionContext, WorldAddress}

  defmodule Unrouted do
    @moduledoc """
    A surface whose door is closed to the person asking and that has no route
    for them: the page answers as if it were not there.
    """

    defexception message: "the page you asked for has no route", plug_status: 404
  end

  def on_mount(:default, params, _session, socket) do
    case WorldAddress.refuse_live(socket.view, params) do
      nil -> enter(socket)
      refusal -> {:halt, Phoenix.LiveView.redirect(socket, to: refusal)}
    end
  end

  defp enter(socket) do
    actor = socket.assigns[:current_user]
    surface = Surfaces.by_live(socket.view, socket.assigns[:live_action])

    if is_nil(surface) or Surfaces.open?(surface, actor) do
      page = %{
        surface: surface,
        nav: Surfaces.grouped(actor),
        as_of: DateTime.utc_now(),
        actor: actor,
        context: SessionContext.for_actor(actor)
      }

      {:cont,
       socket
       |> Phoenix.Component.assign(surface: surface, page: page, skin: Surfaces.skin(surface))
       |> AttentionBadge.follow(actor)}
    else
      closed(socket, surface)
    end
  end

  # A closed door: a surface with a route for them sends the person to the
  # launcher with a flash naming who it is for; one whose route is not theirs
  # (`AshEnterprise.Surfaces.Doors.closed/2` answers `:no_route`) answers 404,
  # as if the page were not there.
  defp closed(socket, surface) do
    case Doors.closed(surface.door, surface) do
      :no_route ->
        raise Unrouted

      {:redirect, path, message} ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, message.(surface))
         |> Phoenix.LiveView.redirect(to: path)}
    end
  end
end
