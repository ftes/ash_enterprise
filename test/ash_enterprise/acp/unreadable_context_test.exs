defmodule AshEnterprise.Acp.UnreadableContextTest do
  @moduledoc """
  An assistant's call for a person whose roles cannot be read ends with an error that says
  to try again. It runs nothing: not with less than the person holds, and not with what
  they held when the session was opened.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.AttentionFixtures, only: [break!: 1, repair!: 1]
  import ExUnit.CaptureLog

  alias AshAcp.Server
  alias AshEnterprise.Acp.SessionStore
  alias AshEnterprise.Security.UserRole
  alias AshEnterprise.Test.DailyFixtures

  setup do
    admin = DailyFixtures.tenant!()
    previous = Application.get_env(:ash_enterprise, :acp_operator_email)
    Application.put_env(:ash_enterprise, :acp_operator_email, to_string(admin.user.email))

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ash_enterprise, :acp_operator_email, previous),
        else: Application.delete_env(:ash_enterprise, :acp_operator_email)
    end)

    %{admin: admin, server: Server.new(AshAcp.config())}
  end

  defp call(server, id, method, params) do
    {response, updates, server} =
      Server.handle_message(
        %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params},
        server
      )

    {response, updates, server}
  end

  defp opened!(server) do
    {response, _updates, server} = call(server, 1, "session/new", %{"cwd" => "/tmp"})
    {response["result"]["sessionId"], server}
  end

  defp prompt(server, id, session, text) do
    call(server, id, "session/prompt", %{
      "sessionId" => session,
      "prompt" => [%{"type" => "text", "text" => text}]
    })
  end

  defp names_nothing_that_failed(response) do
    text = inspect(response)

    for detail <- ~w(user_role UserRole SELECT Postgrex relation ActorContext),
        do: refute(text =~ detail)
  end

  test "a prompt ends with an error, and the next one is answered", %{server: server} do
    {session, server} = opened!(server)

    break!("user_roles")

    {{response, updates, server}, log} =
      with_log(fn -> prompt(server, 2, session, "list business units") end)

    assert response["error"]["data"]["reason"] =~ "on our side"
    assert updates == []
    names_nothing_that_failed(response)
    assert log =~ "AshEnterprise.Security.UserRole"

    repair!("user_roles")
    {response, updates, _server} = prompt(server, 3, session, "list business units")
    assert response["result"]["stopReason"] == "end_turn"
    assert "agent_message_chunk" in Enum.map(updates, & &1["params"]["update"]["sessionUpdate"])
  end

  test "a role taken away since the session opened is not used instead", %{
    admin: admin,
    server: server
  } do
    {session, server} = opened!(server)

    for role <- Ash.read!(UserRole, authorize?: false, tenant: admin.tenant),
        do: Ash.destroy!(role, authorize?: false, tenant: admin.tenant)

    {:ok, stored} = SessionStore.load(session)
    assert map_size(stored.actor.__ash_platform_context__.grants) > 0

    break!("user_roles")

    capture_log(fn ->
      {response, updates, _server} = prompt(server, 2, session, "list business units")
      assert response["error"]
      assert updates == []

      # Nor by a turn that reached the store without one: it runs as nobody.
      assert {:ok, %{actor: nil}} =
               SessionStore.append_message(stored, :user, "list business units")
    end)
  end

  test "a session is not opened for somebody with less", %{server: server} do
    break!("user_roles")

    {{response, _updates, server}, log} =
      with_log(fn -> call(server, 1, "session/new", %{"cwd" => "/tmp"}) end)

    assert response["error"]["message"] == "session could not be created"
    assert response["error"]["data"]["reason"] =~ "try_again"
    names_nothing_that_failed(response)
    assert log =~ "AshEnterprise.Security.UserRole"

    repair!("user_roles")
    assert {session, _server} = opened!(server)
    assert is_binary(session)
  end

  test "the list of surfaces is an error, not a shorter list", %{server: server} do
    break!("user_roles")

    capture_log(fn ->
      {response, _updates, _server} = call(server, 1, "_ash/surfaces/list", %{})
      assert response["error"]["data"]["reason"] =~ "on our side"
      names_nothing_that_failed(response)
    end)
  end
end
