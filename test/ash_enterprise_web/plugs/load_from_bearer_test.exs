defmodule AshEnterpriseWeb.Plugs.LoadFromBearerTest do
  @moduledoc """
  What `AshEnterpriseWeb.Plugs.LoadFromBearer` answers when an API key's lookup does not
  admit it. A key the lookup refuses (absent, unknown, revoked, expired) is 401. A lookup
  that fails, so that nobody knows whether the key is good, is a logged 503: an outage must
  not read as a bad key, to the client or in the audit chain. Either way the request stops,
  so the split changes no one's access. The other refusals (a deactivated owner, a malformed
  key) are in `AshEnterprise.Accounts.ApiKeyTest`.

  Async: the lookup that fails is one made by a process the test's sandbox has not allowed,
  which only manual mode refuses. That is how the browser tier's request lost its key in
  issue #242.
  """

  use AshEnterprise.DataCase, async: true

  import ExUnit.CaptureLog

  require Ash.Query

  alias AshEnterprise.Accounts.{ApiKey, User}
  alias AshEnterprise.Security.AuthenticationEvent
  alias AshEnterpriseWeb.Plugs.LoadFromBearer

  @password "test-password-1234"

  defp register! do
    User
    |> Ash.Changeset.for_create(
      :register_with_password,
      %{
        email: "bearer-#{System.unique_integer([:positive])}@example.test",
        password: @password,
        password_confirmation: @password
      },
      authorize?: false
    )
    |> Ash.create!()
  end

  defp issue!(user) do
    ApiKey
    |> Ash.Changeset.for_create(
      :issue,
      %{user_id: user.id, name: "ci", expires_at: DateTime.add(DateTime.utc_now(), 3600)},
      authorize?: false
    )
    |> Ash.create!()
  end

  defp plaintext(key), do: key.__metadata__.plaintext_api_key

  defp call(bearer, accept \\ "application/json") do
    Plug.Test.conn(:get, "/")
    |> Plug.Conn.put_req_header("accept", accept)
    |> Plug.Conn.put_req_header("authorization", "Bearer " <> bearer)
    |> LoadFromBearer.call(LoadFromBearer.init([]))
  end

  # Runs `fun` in a process with no sandbox allowance: not a Task, whose `$callers` would
  # lead the pool back to this test's connection.
  defp unallowed(fun) do
    parent = self()
    ref = make_ref()
    spawn(fn -> send(parent, {ref, fun.()}) end)
    assert_receive {^ref, result}, 10_000
    result
  end

  # A key in the issued format (prefix, base62 token, base62 CRC32) whose id was never
  # issued: the same random bytes as `key`, another id.
  defp unknown_key(key) do
    ["aek", middle, _crc] = String.split(plaintext(key), "_", parts: 3)

    {:ok, <<random::binary-size(32), _id::binary-size(16)>>} =
      AshAuthentication.Base.bindecode62(middle)

    token = random <> Ecto.UUID.bingenerate()

    "aek_" <>
      AshAuthentication.Base.encode62(token) <>
      "_" <> AshAuthentication.Base.encode62(:erlang.crc32(token))
  end

  defp rejections do
    AuthenticationEvent
    |> Ash.Query.filter(door == :api_key and reason == :api_key_rejected)
    |> Ash.count!(authorize?: false)
  end

  describe "a key the lookup refuses is 401" do
    test "absent: an empty key under the prefix" do
      conn = call("aek_")
      assert conn.halted
      assert conn.status == 401
    end

    test "unknown: a well-formed key that was never issued" do
      key = register!() |> issue!()

      conn = call(unknown_key(key))
      assert conn.halted
      assert conn.status == 401
      assert conn.assigns[:current_user] == nil
    end

    test "revoked" do
      key = register!() |> issue!()
      Ash.destroy!(key, authorize?: false)

      assert call(plaintext(key)).status == 401
    end

    test "expired" do
      key = register!() |> issue!()

      Ecto.Adapters.SQL.query!(Repo, "UPDATE api_keys SET expires_at = $1 WHERE id = $2", [
        DateTime.add(DateTime.utc_now(), -1),
        Ecto.UUID.dump!(key.id)
      ])

      assert call(plaintext(key)).status == 401
    end

    test "and the refusal is recorded" do
      before = rejections()
      call("aek_")
      assert rejections() == before + 1
    end
  end

  describe "a lookup that fails is a logged 503, not a 401" do
    test "the key is live, but the lookup cannot reach the database" do
      key = register!() |> issue!()

      {conn, log} = with_log(fn -> unallowed(fn -> call(plaintext(key)) end) end)

      assert conn.halted
      assert conn.status == 503
      assert conn.resp_body == ~s({"error":"Service Unavailable"})
      assert conn.assigns[:current_user] == nil
      assert log =~ "API key not checked, the lookup failed"
      assert log =~ "DBConnection.OwnershipError"
      refute log =~ plaintext(key)

      # The failure is not a rejection: nothing claims the key was refused.
      refute log =~ "api_key_rejected"
      assert rejections() == 0

      # The same key, from a process the sandbox knows, is admitted: the 503 was the
      # lookup's, not the key's.
      admitted = call(plaintext(key))
      refute admitted.halted
      assert admitted.assigns.current_user.id == key.user_id
    end

    test "answered in plain text to a client that does not ask for JSON" do
      key = register!() |> issue!()

      {conn, _log} =
        with_log(fn -> unallowed(fn -> call(plaintext(key), "text/plain") end) end)

      assert conn.status == 503
      assert conn.resp_body == "Service Unavailable"
    end
  end
end
