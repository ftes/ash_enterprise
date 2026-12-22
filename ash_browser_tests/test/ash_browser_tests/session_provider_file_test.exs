defmodule AshBrowserTests.SessionProviderFileTest do
  @moduledoc false
  # The file-reading session provider: a Playwright storage state with a few
  # keys of its own, in a file only its owner can read.
  use ExUnit.Case, async: true

  alias AshBrowserTests.Journeys.Session
  alias AshBrowserTests.Journeys.SessionProvider.File, as: FileProvider

  @persona %{name: :admin, role: :admin, actor: nil, app: :spa, locale: "en"}
  @token ~s|{"access_token":"tok-abcdefghijklmnop","user":"u-1"}|

  setup do
    folder =
      Path.join(System.tmp_dir!(), "session-provider-#{System.unique_integer([:positive])}")

    File.mkdir_p!(folder)
    File.chmod!(folder, 0o700)
    on_exit(fn -> File.rm_rf!(folder) end)
    %{folder: folder}
  end

  defp state(overrides \\ %{}) do
    Map.merge(
      %{
        "schema" => "journey-session/1",
        "persona" => "admin",
        "origin" => "https://app.test",
        "minted_at" => "2026-12-07T04:00:00Z",
        "expires_at" => DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601(),
        "cookies" => [],
        "origins" => [
          %{
            "origin" => "https://app.test",
            "localStorage" => [%{"name" => "auth", "value" => @token}]
          }
        ]
      },
      overrides
    )
  end

  defp put!(folder, name, json, mode \\ 0o600) do
    path = Path.join(folder, name)
    File.write!(path, if(is_binary(json), do: json, else: Jason.encode!(json)))
    File.chmod!(path, mode)
    path
  end

  test "reads a storage state written for the persona", %{folder: folder} do
    put!(folder, "admin.json", state())

    assert {:ok, %Session{} = session} =
             FileProvider.session(@persona, path: Path.join(folder, "{persona}.json"))

    assert session.cookies == []
    assert [%{origin: "https://app.test", name: "auth", value: @token}] = session.local_storage
    assert DateTime.compare(session.expires_at, DateTime.utc_now()) == :gt

    # The token inside the stored JSON is a secret of its own, as is the whole value.
    assert "tok-abcdefghijklmnop" in Session.secrets(session)
    assert @token in Session.secrets(session)
    refute inspect(session) =~ "tok-"
  end

  test "takes cookies as a storage state writes them, and flat entries", %{folder: folder} do
    put!(
      folder,
      "admin.json",
      state(%{
        "schema" => nil,
        "cookies" => [
          %{
            "name" => "app_session",
            "value" => "cookie-value-1234",
            "domain" => "app.test",
            "path" => "/",
            "expires" => -1,
            "httpOnly" => true,
            "secure" => true,
            "sameSite" => "Lax",
            "partitionKey" => "https://app.test"
          }
        ],
        "origins" => [],
        "local_storage" => [%{"origin" => "https://app.test", "name" => "a", "value" => "b"}]
      })
      |> Map.delete("schema")
    )

    assert {:ok, session} = FileProvider.session(@persona, path: Path.join(folder, "admin.json"))

    assert [%{name: "app_session", http_only: true, same_site: "Lax", expires: -1} = cookie] =
             session.cookies

    refute Map.has_key?(cookie, :partitionKey)
    assert [%{name: "a"}] = session.local_storage
  end

  test "an expires_at already past reads as an expired session", %{folder: folder} do
    put!(folder, "admin.json", state(%{"expires_at" => "2020-01-01T00:00:00Z"}))
    assert {:ok, session} = FileProvider.session(@persona, path: Path.join(folder, "admin.json"))
    assert Session.stale?(session, DateTime.utc_now(), 0)
  end

  test "refuses a file others can read", %{folder: folder} do
    path = put!(folder, "admin.json", state(), 0o644)
    assert {:error, reason} = FileProvider.session(@persona, path: path)
    assert reason =~ "can be read by others"
  end

  test "refuses a file in a folder others can write", %{folder: folder} do
    path = put!(folder, "admin.json", state())
    File.chmod!(folder, 0o777)
    assert {:error, reason} = FileProvider.session(@persona, path: path)
    assert reason =~ "can be written by others"
  end

  test "refuses a format it does not know", %{folder: folder} do
    path = put!(folder, "admin.json", state(%{"schema" => "journey-session/2"}))
    assert {:error, reason} = FileProvider.session(@persona, path: path)
    assert reason =~ ~s|"journey-session/2"|
  end

  test "refuses another persona's session", %{folder: folder} do
    path = put!(folder, "admin.json", state(%{"persona" => "member"}))
    assert {:error, reason} = FileProvider.session(@persona, path: path)
    assert reason =~ "another persona"
  end

  test "names what is wrong, never a value", %{folder: folder} do
    path =
      put!(folder, "admin.json", ~s|{"expires_at": "soon", "cookies": "tok-abcdefghijklmnop"}|)

    assert {:error, reason} = FileProvider.session(@persona, path: path)
    refute reason =~ "tok-"

    path = put!(folder, "bad.json", ~s|{"cookies": [tok-abcdefghijklmnop|)
    assert {:error, reason} = FileProvider.session(@persona, path: path)
    assert reason =~ "is not JSON"
    refute reason =~ "tok-"

    path =
      put!(
        folder,
        "shape.json",
        state(%{"cookies" => [%{"name" => "x", "value" => "tok-abcdefghijklmnop"}]})
      )

    assert {:error, reason} = FileProvider.session(@persona, path: path)
    assert reason =~ "names no url or domain"
    refute reason =~ "tok-"
  end

  test "a missing file is an error, not a raise", %{folder: folder} do
    assert {:error, reason} =
             FileProvider.session(@persona, path: Path.join(folder, "nobody.json"))

    assert reason =~ "cannot be read"
  end
end
