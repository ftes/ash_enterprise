defmodule AshEnterpriseWeb.UnreadablePersonTest do
  @moduledoc """
  What a person, and a client calling for one, meets while who they are or what they hold
  cannot be read: an answer that says the trouble is ours and to try again. They are shown
  nothing they may not see, they do not lose what they hold, and they stay signed in.
  """

  # Serial: `AttentionFixtures.break!/1` renames a shared table (ALTER TABLE) inside the
  # test's transaction, which locks it against every other test until this one ends.
  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.AttentionFixtures, only: [break!: 1, repair!: 1]
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Security.AuthenticationEvent
  alias AshEnterpriseWeb.SessionToken
  alias AshPlatform.Security.ActorContext.Unavailable

  # What a person holds, their session, and the person.
  @sources ~w(user_roles tokens users)

  setup do
    n = System.unique_integer([:positive])
    %{user: user} = Seeder.seed_tenant(name: "Unread #{n}", unique_name: "unread-#{n}")
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)
    %{user: user, token: token}
  end

  defp signed_in(conn, token),
    do: conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)

  defp bearer(token, accept) do
    build_conn()
    |> put_req_header("accept", accept)
    |> put_req_header("authorization", "Bearer " <> token)
  end

  defp post_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  # The answer of a request that ends with 503, and what was logged meanwhile.
  defp unavailable(request) do
    {{503, headers, body}, log} = with_log(fn -> assert_error_sent(503, request) end)
    {Map.new(headers), body, log}
  end

  defp names_nothing_that_failed(body) do
    for detail <- ~w(user_role tokens_gone SELECT Postgrex relation Unavailable ActorContext),
        do: refute(body =~ detail)
  end

  describe "a page" do
    for source <- @sources do
      test "#{source} cannot be read: says it is our side, and the person is still signed in", %{
        conn: conn,
        token: token
      } do
        # A browser from here on: what it sends is the cookie of the page before.
        conn = conn |> signed_in(token) |> get(~p"/app")
        assert html_response(conn, 200)

        break!(unquote(source))
        {headers, body, _log} = unavailable(fn -> get(conn, ~p"/app") end)

        assert headers["content-type"] =~ "text/html"
        page = LazyHTML.from_document(body)
        assert LazyHTML.attribute(LazyHTML.query(page, "html"), "lang") == ["en"]
        assert page |> LazyHTML.query("#unavailable h1") |> LazyHTML.text() =~ "on our side"
        assert page |> LazyHTML.query("#unavailable p") |> LazyHTML.text() =~ "try again"
        assert Enum.count(LazyHTML.query(page, "#unavailable-retry")) == 1
        # Nothing of the application, which would be somebody's with less.
        assert Enum.empty?(LazyHTML.query(page, "nav, [data-phx-main]"))
        names_nothing_that_failed(body)

        # The session cookie is not touched, so the same session opens the page after.
        refute Map.has_key?(headers, "set-cookie")
        repair!(unquote(source))
        assert conn |> get(~p"/app") |> html_response(200)
      end
    end

    test "is in French for whoever reads French", %{conn: conn, token: token} do
      break!("user_roles")

      asked = conn |> signed_in(token) |> put_req_header("accept-language", "fr-CA,en;q=0.5")
      {_headers, body, _log} = unavailable(fn -> get(asked, ~p"/app") end)
      assert body =~ ~s(lang="fr")
      assert body =~ "de notre côté"
      assert body =~ "Réessayer"
      refute body =~ "on our side"

      # The language the session remembers, which is the organization's, comes first.
      remembered = conn |> signed_in(token) |> Plug.Conn.put_session("locale", "fr")
      {_headers, body, _log} = unavailable(fn -> get(remembered, ~p"/app") end)
      assert body =~ ~s(lang="fr")
    end

    test "the error the log gets says what failed", %{conn: conn, token: token} do
      break!("user_roles")

      error = assert_raise Unavailable, fn -> get(signed_in(conn, token), ~p"/app") end
      assert Exception.message(error) =~ "AshEnterprise.Security.UserRole"
    end

    test "a session that could not be checked is not recorded as one that ended", %{
      conn: conn,
      token: token
    } do
      break!("tokens")
      unavailable(fn -> get(signed_in(conn, token), ~p"/app") end)
      repair!("tokens")

      assert Ash.read!(AuthenticationEvent, authorize?: false) == []
    end

    test "nobody signed in is still sent to sign in", %{conn: conn} do
      for source <- @sources, do: break!(source)
      assert conn |> get(~p"/app") |> redirected_to() == ~p"/sign-in"
    end
  end

  describe "a page that is already open" do
    defp connected(conn, token) do
      {:ok, view, _html} = conn |> signed_in(token) |> live(~p"/app")
      render_async(view, 10_000)
      view
    end

    defp filter(view, text),
      do: render_change(view, "filter", %{"launch" => %{"q" => text}})

    for source <- @sources do
      test "#{source} cannot be read: the event is not handled, and the page stays", %{
        conn: conn,
        token: token
      } do
        view = connected(conn, token)
        before = filter(view, "")

        break!(unquote(source))
        {html, log} = with_log(fn -> filter(view, "zzz-no-such-surface") end)

        # Said to the person, with everything they had on the page as it was.
        assert view |> element("#flash-error") |> render() =~ "on our side"
        assert links(html) == links(before)
        names_nothing_that_failed(html)
        assert log =~ "A page's event was not handled"
        refute_redirected(view, ~p"/sign-in")

        # The same page goes on when the trouble is over.
        repair!(unquote(source))
        assert links(filter(view, "zzz-no-such-surface")) != links(before)
      end
    end

    defp links(html) do
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("main a[href]")
      |> LazyHTML.attribute("href")
      |> MapSet.new()
    end

    test "says so in French", %{conn: conn, token: token} do
      {:ok, view, _html} =
        conn |> put_req_header("accept-language", "fr") |> signed_in(token) |> live(~p"/app")

      break!("user_roles")
      capture_log(fn -> filter(view, "a") end)
      assert view |> element("#flash-error") |> render() =~ "de notre côté"
    end

    test "connecting again does not send the person to sign in", %{conn: conn, token: token} do
      for source <- @sources do
        opened = conn |> signed_in(token) |> get(~p"/app")
        break!(source)

        capture_log(fn ->
          assert {%Unavailable{}, _stack} = catch_exit_reason(fn -> live(opened) end)
        end)

        repair!(source)
        assert {:ok, _view, _html} = live(opened)
      end
    end

    test "nor does a navigation within the page", %{conn: conn, token: token} do
      Process.flag(:trap_exit, true)
      view = connected(conn, token)
      break!("tokens")

      capture_log(fn ->
        assert {%Unavailable{}, _stack} =
                 catch_exit_reason(fn -> render_patch(view, ~p"/app?for=everyone") end)
      end)
    end

    # The reason a LiveView process died with, as its caller sees it.
    defp catch_exit_reason(fun) do
      fun.()
      flunk("the LiveView did not stop")
    rescue
      error in Unavailable -> {error, __STACKTRACE__}
    catch
      :exit, {{{%_{}, _stack} = reason, _call}, _from} -> reason
      :exit, {{%_{}, _stack} = reason, _call} -> reason
    end
  end

  describe "a client with a token" do
    @graphql %{"query" => "{ __typename }"}
    @tools %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list", "params" => %{}}

    for source <- @sources, accept <- ["application/json", "*/*"] do
      test "#{source} cannot be read: 503 in JSON to one that accepts #{accept}", %{token: token} do
        requests = [
          fn -> get(bearer(token, unquote(accept)), "/api/json/teams") end,
          fn -> post_json(bearer(token, unquote(accept)), "/gql", @graphql) end,
          fn -> post_json(bearer(token, unquote(accept)), "/mcp", @tools) end
        ]

        for request <- requests, do: assert(request.().status == 200)

        break!(unquote(source))

        for request <- requests do
          {headers, body, _log} = unavailable(request)
          assert headers["content-type"] =~ "json"
          assert Jason.decode!(body) == %{"errors" => %{"detail" => "Service Unavailable"}}
        end
      end
    end

    test "a token nobody can use is refused as before, whatever can be read" do
      assert bearer("not-a-token", "*/*") |> post_json("/mcp", @tools) |> response(401)
      for source <- @sources, do: break!(source)
      assert bearer("not-a-token", "*/*") |> post_json("/mcp", @tools) |> response(401)
    end
  end

  describe "a session token" do
    test "is live, or has ended, or could not be read", %{user: user, token: token} do
      assert SessionToken.live?(token)
      assert_raise Unavailable, fn -> SessionToken.ended!(token) end

      for source <- ~w(tokens users) do
        break!(source)
        assert_raise Unavailable, fn -> SessionToken.live?(token) end
        assert_raise Unavailable, fn -> SessionToken.ended!(token) end
        repair!(source)
      end

      :ok = AshAuthentication.TokenResource.Actions.revoke(AshEnterprise.Accounts.Token, token)
      refute SessionToken.live?(token)
      assert SessionToken.ended!(token) == :ok

      # One that is not ours is no session, and nothing is read to say so.
      {:ok, other, _claims} = AshAuthentication.Jwt.token_for_user(user)
      [header, claims, _signature] = String.split(other, ".")
      break!("tokens")
      refute SessionToken.live?(Enum.join([header, claims, "forged"], "."))
      refute SessionToken.live?("not-a-token")
    end
  end
end
