defmodule AshEnterpriseWeb.UnreachableDatabaseTest do
  @moduledoc """
  While the database does not answer at all, the answer that says so must need no database
  itself. (One source that cannot be read is in `AshEnterpriseWeb.UnreadablePersonTest`.)
  """

  # Async, so the sandbox is not shared and a process can be without a connection.
  use AshEnterpriseWeb.ConnCase, async: true

  import ExUnit.CaptureLog

  alias AshEnterprise.Platform.Seeder

  setup do
    n = System.unique_integer([:positive])
    %{user: user} = Seeder.seed_tenant(name: "Away #{n}", unique_name: "away-#{n}")
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)
    %{token: token}
  end

  # Runs `request` in a process the sandbox gives no connection, so every read fails: not a
  # Task, whose `$callers` would lead the pool back to this test's connection.
  defp unavailable(request) do
    parent = self()
    ref = make_ref()

    log =
      capture_log(fn ->
        spawn(fn -> send(parent, {ref, assert_error_sent(503, request)}) end)
        assert_receive {^ref, sent}, 20_000
        send(parent, {:sent, sent})
      end)

    assert_received {:sent, {503, headers, body}}
    {Map.new(headers), body, log}
  end

  defp signed_in(conn, token),
    do: conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)

  test "a page says it is our side, and the person is signed in when it is back", %{
    conn: conn,
    token: token
  } do
    conn = conn |> signed_in(token) |> get(~p"/app")
    assert html_response(conn, 200)

    for path <- [~p"/app", ~p"/sign-in"] do
      {headers, body, log} = unavailable(fn -> get(conn, path) end)

      assert body =~ "on our side"
      refute body =~ "DBConnection"
      refute Map.has_key?(headers, "set-cookie")
      assert log =~ "DBConnection.OwnershipError"
    end

    assert conn |> get(~p"/app") |> html_response(200)
  end

  test "a client with a token gets a 503 in JSON", %{conn: conn, token: token} do
    conn = put_req_header(conn, "authorization", "Bearer " <> token)

    {headers, body, _log} = unavailable(fn -> get(conn, "/api/json/teams") end)

    assert headers["content-type"] =~ "json"
    assert Jason.decode!(body) == %{"errors" => %{"detail" => "Service Unavailable"}}
  end
end
