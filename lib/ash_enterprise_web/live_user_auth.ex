defmodule AshEnterpriseWeb.LiveUserAuth do
  @moduledoc """
  Helpers for authenticating users in LiveViews.

  ## The actor's context

  `AshEnterpriseWeb.Plugs.LoadActorContext` attaches the signed-in user's
  `AshEnterprise.Security.ActorContext` to the conn, which reaches a
  LiveView's dead render. The connected mount does not get it: AshAuthentication
  loads the user from the session again, as a bare `User`, and every policy
  check would then rebuild the whole context (`ActorContext.for_actor/2`'s
  fallback) — several queries per check. So `:live_user_required` and
  `:live_user_optional` attach it to `:current_user` when it is missing (once
  per mount), and rebuild it before each event, which is a LiveView's
  equivalent of a request: what an event decides is authorized against the
  person's roles, shares and live tasks as they are now, not as they were when
  the page opened.

  ## The session's bound

  A connected LiveView outlives the request that opened it, so it would otherwise
  keep acting on a session token long after the token expired. The same two
  on_mounts read the expiry (`exp`) of the session token the page was opened with
  and stop the socket there: an event that arrives after it is not handled, and a
  timer sends an idle page to sign-in when the token runs out. The token's lifetime
  is `AshEnterprise.Accounts.TokenPolicy`'s, which the session cookie shares.

  An expiry is not the only way a session ends: deactivating a person revokes their
  tokens, a password change does, and so does signing out. So before each event, and
  before each navigation within the page (a patch), the page
  also checks that its session is still good, as a new request would: the token verifies,
  is still stored for sign-in and not revoked, and its subject is still a user who may sign
  in (`get_by_subject` does not find a deactivated one). If not, the event is not handled
  and the page goes to sign-in. Only then is the context rebuilt. The check reads the
  database, as the context's rebuild does; a page with no event or navigation in flight is
  not interrupted until its next one or its token's expiry. Messages the page receives
  (`handle_info`) are not checked.

  ## When it cannot be read

  A check that fails says nothing about the person, so it neither ends their session nor
  leaves them with less (`AshEnterpriseWeb.SessionToken`,
  `AshPlatform.Security.ActorContext.Unavailable`):

    * an event is not handled. The page stays as it is, with what the person typed, and
      says that the trouble is on our side and to try again. The next event checks again;
    * a mount and a navigation within the page raise. The browser connects again, and loads
      the page when that keeps failing, which answers 503 until the trouble is over.
  """

  import Phoenix.Component
  use AshEnterpriseWeb, :verified_routes
  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Logger

  alias AshEnterprise.Security.ActorContext
  alias AshEnterpriseWeb.SessionToken
  alias AshPlatform.Security.ActorContext.Unavailable

  # This is used for nested liveviews to fetch the current user.
  # To use, place the following at the top of that liveview:
  # on_mount {AshEnterpriseWeb.LiveUserAuth, :current_user}
  def on_mount(:current_user, _params, session, socket) do
    {:cont, AshAuthentication.Phoenix.LiveSession.assign_new_resources(socket, session)}
  end

  def on_mount(:live_user_optional, _params, session, socket) do
    if socket.assigns[:current_user] do
      {:cont,
       socket
       |> bound_by_session(session_expiry(session))
       |> with_actor_context()
       |> refresh_before_events(session["user_token"])}
    else
      nobody_signed_in!(session)
      {:cont, assign(socket, :current_user, nil)}
    end
  end

  def on_mount(:live_user_required, _params, session, socket) do
    if socket.assigns[:current_user] do
      {:cont,
       socket
       |> bound_by_session(session_expiry(session))
       |> with_actor_context()
       |> refresh_before_events(session["user_token"])}
    else
      nobody_signed_in!(session)
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/sign-in")}
    end
  end

  def on_mount(:live_no_user, _params, session, socket) do
    if socket.assigns[:current_user] do
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}
    else
      nobody_signed_in!(session)
      {:cont, assign(socket, :current_user, nil)}
    end
  end

  # AshAuthentication's own on_mount leaves no user when it could not load them, too.
  defp nobody_signed_in!(%{"user_token" => token}) when is_binary(token),
    do: SessionToken.ended!(token)

  defp nobody_signed_in!(_session), do: :ok

  @doc """
  `socket` with its `:current_user` carrying an `ActorContext`: the one it
  already has (the dead render's, from the plug), else one built now.
  """
  @spec with_actor_context(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def with_actor_context(socket), do: assign_context(socket, &ActorContext.for_actor/1)

  @doc "`socket` with `:current_user`'s `ActorContext` built afresh."
  @spec refresh_actor_context(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def refresh_actor_context(socket), do: assign_context(socket, &ActorContext.build/1)

  @doc """
  The expiry, in Unix seconds, of the session token in a LiveView's `session`, or
  nil when it carries none. The token was verified when the user was loaded from it;
  this only reads its `exp`.
  """
  @spec session_expiry(map()) :: integer() | nil
  def session_expiry(%{"user_token" => token}) when is_binary(token) do
    case AshAuthentication.Jwt.peek(token) do
      {:ok, %{"exp" => exp}} when is_integer(exp) -> exp
      _ -> nil
    end
  end

  def session_expiry(_session), do: nil

  @doc """
  Whether the session `token` still signs its user in (`AshEnterpriseWeb.SessionToken.live?/1`,
  which raises when that could not be read). True for a session with no token, which has no
  stored session to end.
  """
  @spec session_live?(String.t() | nil) :: boolean()
  def session_live?(nil), do: true
  def session_live?(token), do: SessionToken.live?(token)

  @doc "Whether a session that expires at `exp` (Unix seconds) has expired at `now`."
  @spec expired?(integer() | nil, integer()) :: boolean()
  def expired?(nil, _now), do: false
  def expired?(exp, now), do: now >= exp

  # Before the context refresh, so an expired session rebuilds nothing. Detached first,
  # for the same reason as below.
  defp bound_by_session(socket, nil), do: socket

  defp bound_by_session(socket, exp) do
    if Phoenix.LiveView.connected?(socket), do: schedule_expiry(exp)

    socket
    |> Phoenix.LiveView.detach_hook(:session_bound, :handle_event)
    |> Phoenix.LiveView.detach_hook(:session_bound, :handle_info)
    |> Phoenix.LiveView.attach_hook(:session_bound, :handle_event, fn _event, _params, socket ->
      if expired?(exp, now()), do: {:halt, end_session(socket)}, else: {:cont, socket}
    end)
    |> Phoenix.LiveView.attach_hook(:session_bound, :handle_info, fn
      {__MODULE__, :session_expired}, socket ->
        if expired?(exp, now()) do
          {:halt, end_session(socket)}
        else
          schedule_expiry(exp)
          {:halt, socket}
        end

      _message, socket ->
        {:cont, socket}
    end)
  end

  defp schedule_expiry(exp) do
    delay = max(exp * 1000 - System.os_time(:millisecond), 0)
    Process.send_after(self(), {__MODULE__, :session_expired}, delay)
  end

  defp end_session(socket) do
    end_session(socket, gettext("Your session has expired. Sign in again."))
  end

  defp end_session(socket, message) do
    socket
    |> Phoenix.LiveView.put_flash(:error, message)
    |> Phoenix.LiveView.redirect(to: ~p"/sign-in")
  end

  defp now, do: System.os_time(:second)

  # Detached first: a LiveView that declares this on_mount itself, inside a
  # live_session that declares it too, mounts it twice. A session that has ended since the
  # page connected (the person deactivated, the token revoked, signed out) handles nothing
  # more: no event, and no navigation within the page (a patch, or the params a connected
  # mount handles). The dead render is not checked here, because the request that made it
  # was. A message to the page (`handle_info`) is not checked.
  defp refresh_before_events(socket, token) do
    socket
    |> Phoenix.LiveView.detach_hook(:actor_context, :handle_event)
    |> Phoenix.LiveView.attach_hook(:actor_context, :handle_event, fn _event, _params, socket ->
      before_event(socket, token)
    end)
    |> check_before_navigation(token)
  end

  defp before_event(socket, token) do
    if session_live?(token) do
      {:cont, refresh_actor_context(socket)}
    else
      {:halt, session_ended(socket)}
    end
  rescue
    error in Unavailable ->
      Logger.error("A page's event was not handled: " <> Exception.message(error))
      {:halt, Phoenix.LiveView.put_flash(socket, :error, not_handled())}
  end

  defp not_handled do
    gettext("This is a problem on our side, so nothing was done. Wait a moment, then try again.")
  end

  # Only a view mounted at the router navigates; a nested or isolated one cannot take a
  # `:handle_params` hook at all.
  defp check_before_navigation(%{router: nil} = socket, _token), do: socket

  defp check_before_navigation(socket, token) do
    socket
    |> Phoenix.LiveView.detach_hook(:actor_context, :handle_params)
    |> Phoenix.LiveView.attach_hook(:actor_context, :handle_params, fn _params, _uri, socket ->
      cond do
        not Phoenix.LiveView.connected?(socket) -> {:cont, socket}
        session_live?(token) -> {:cont, socket}
        true -> {:halt, session_ended(socket)}
      end
    end)
  end

  defp session_ended(socket),
    do: end_session(socket, gettext("Your session has ended. Sign in again."))

  defp assign_context(socket, context_for) do
    case socket.assigns[:current_user] do
      %AshEnterprise.Accounts.User{} = user ->
        assign(socket, :current_user, ActorContext.attach(user, context_for.(user)))

      _other ->
        socket
    end
  end
end
