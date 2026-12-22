defmodule AshEnterpriseWeb.SessionBoundsTest do
  @moduledoc """
  A browser session is bounded three ways by one lifetime (`Accounts.TokenPolicy`,
  8 hours): the session token expires, the session cookie that carries it expires with
  it, and a LiveView connected before the token expired stops acting when it does. A
  LiveView also stops acting when its session ends sooner: the person deactivated, or the
  token revoked by a password change.
  """

  use AshEnterpriseWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias AshEnterprise.Accounts.TokenPolicy
  alias AshEnterprise.Platform.Seeder
  alias AshEnterpriseWeb.{Endpoint, LiveUserAuth}

  setup do
    n = System.unique_integer([:positive])
    %{user: user} = Seeder.seed_tenant(name: "Bounds #{n}", unique_name: "bounds-#{n}")
    %{user: user}
  end

  test "the session cookie expires with the session token", %{conn: conn} do
    assert Endpoint.session_options()[:max_age] == TokenPolicy.seconds()
    assert TokenPolicy.seconds() == 8 * 3600

    conn = get(conn, ~p"/sign-in")
    assert %{max_age: max_age} = conn.resp_cookies["_ash_enterprise_key"]
    assert max_age == TokenPolicy.seconds()
  end

  test "a session with no token, or an unreadable one, has no expiry to act on" do
    assert LiveUserAuth.session_expiry(%{}) == nil
    assert LiveUserAuth.session_expiry(%{"user_token" => "not-a-jwt"}) == nil
    refute LiveUserAuth.expired?(nil, System.os_time(:second))
  end

  test "an expiry is reached at its own second, not before" do
    assert LiveUserAuth.expired?(100, 100)
    assert LiveUserAuth.expired?(100, 101)
    refute LiveUserAuth.expired?(100, 99)
  end

  # A connected launcher, opened with a stored session token the way sign-in stores one.
  defp connected(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)
    conn = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)
    {:ok, view, _html} = live(conn, ~p"/app")
    {view, token}
  end

  defp filter(view), do: render_change(view, "filter", %{"launch" => %{"q" => "a"}})

  test "a live view of a user deactivated since it connected handles no further event",
       %{conn: conn, user: user} do
    {view, _token} = connected(conn, user)

    user |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false) |> Ash.update!()

    assert {:error, {:redirect, %{to: "/sign-in"}}} = filter(view)
    assert {"/sign-in", flash} = assert_redirect(view)
    assert flash["error"] =~ "ended"
  end

  test "a live view whose session token was revoked since it connected handles no further event",
       %{conn: conn, user: user} do
    {view, token} = connected(conn, user)

    # A password change revokes the stored token, as deactivation does.
    :ok = AshAuthentication.TokenResource.Actions.revoke(AshEnterprise.Accounts.Token, token)

    assert {:error, {:redirect, %{to: "/sign-in"}}} = filter(view)
  end

  test "a live view whose token was revoked stops at its next patch navigation",
       %{conn: conn, user: user} do
    {view, token} = connected(conn, user)

    :ok = AshAuthentication.TokenResource.Actions.revoke(AshEnterprise.Accounts.Token, token)

    assert {:error, {:redirect, %{to: "/sign-in"}}} = render_patch(view, ~p"/app?for=everyone")
    assert {"/sign-in", flash} = assert_redirect(view)
    assert flash["error"] =~ "ended"
  end

  test "a live view whose session is still good follows its patch navigation",
       %{conn: conn, user: user} do
    {view, _token} = connected(conn, user)

    assert is_binary(render_patch(view, ~p"/app?for=everyone"))
  end

  test "sign-out revokes the stored token and an open live view stops at its next event",
       %{conn: conn, user: user} do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)
    conn = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)
    {:ok, view, _html} = live(conn, ~p"/app")

    refute AshAuthentication.TokenResource.Actions.token_revoked?(
             AshEnterprise.Accounts.Token,
             token
           )

    signed_out = delete(conn, ~p"/sign-out")
    assert redirected_to(signed_out) == ~p"/"

    assert AshAuthentication.TokenResource.Actions.token_revoked?(
             AshEnterprise.Accounts.Token,
             token
           )

    refute LiveUserAuth.session_live?(token)

    assert {:error, {:redirect, %{to: "/sign-in"}}} = filter(view)
  end

  test "a live view whose session is still good handles its events", %{conn: conn, user: user} do
    {view, _token} = connected(conn, user)

    assert is_binary(filter(view))
    assert is_binary(filter(view))
  end

  # The view must be connected before its token expires, or there is nothing to expire. A
  # token of `lifetime` seconds is spent when the connected mount outlasts it (a slow host:
  # the view is sent to sign-in at its first check), which says nothing about the behaviour
  # under test, so a spent token is replaced by one that lives twice as long. The assertions
  # below still hold the view to its own timer: they pass only if it is redirected at the
  # token's expiry.
  defp connected_before_expiry(conn, user, lifetime \\ 2) do
    {:ok, token, claims} =
      AshAuthentication.Jwt.token_for_user(user, %{}, token_lifetime: {lifetime, :seconds})

    session_conn =
      conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)

    case live(session_conn, ~p"/app") do
      {:ok, view, _html} ->
        {view, token, claims}

      {:error, {:redirect, %{to: "/sign-in"}}} when lifetime < 32 ->
        connected_before_expiry(conn, user, lifetime * 2)
    end
  end

  test "a live view connected before the token expired stops acting after it",
       %{conn: conn, user: user} do
    {view, token, claims} = connected_before_expiry(conn, user)
    monitor = Process.monitor(view.pid)

    assert LiveUserAuth.session_expiry(%{"user_token" => token}) == claims["exp"]

    # No sleep: the view's own timer redirects it at the token's expiry, so wait for that
    # message for as long as the token has left, and then for the view to go down.
    left = max(claims["exp"] * 1000 - System.os_time(:millisecond), 0)
    assert {"/sign-in", flash} = assert_redirect(view, left + 5_000)
    assert flash["error"] =~ "expired"
    assert_receive {:DOWN, ^monitor, :process, _pid, _reason}, 5_000
  end
end
