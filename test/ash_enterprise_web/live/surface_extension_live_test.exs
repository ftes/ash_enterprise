defmodule AshEnterpriseWeb.SurfaceExtensionLiveTest do
  @moduledoc """
  An extension's surfaces on the web (`AshEnterprise.Surfaces.Extension`): routed with no
  edit to the router, behind the same door check as every other surface, in a live session
  of their own, and skinned there and nowhere else.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.DailyFixtures
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias AshEnterprise.Surfaces
  alias AshEnterprise.Test.{FaultyExtension, FieldExtension}

  defp sign_in(conn \\ build_conn(), %{user: user}) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # Whose email says what: `AshEnterprise.Test.FieldExtension`, `FaultyExtension`.
  defp field_lead!, do: person!("field")

  defp person!(prefix),
    do: tenant!(email: "#{prefix}-#{System.unique_integer([:positive])}@example.test")

  defp html_tag(conn, path) do
    [tag] = Regex.run(~r/<html[^>]*>/, conn |> get(path) |> html_response(200))
    tag
  end

  test "a page of its own and a generated one are served, with the application's chrome" do
    lead = field_lead!()

    {:ok, board, _html} = live(sign_in(lead), "/field/board")
    assert has_element?(board, "#field-page", "Field board")
    assert has_element?(board, "#page-header", "Who is where this week.")
    assert has_element?(board, "#nav-field_menu", "Field")
    assert has_element?(board, "#nav-field_board[aria-current=page]")
    assert has_element?(board, "#nav-today")

    {:ok, teams, html} = live(sign_in(lead), "/field/teams")
    assert html =~ "ash-a2ui-surface"
    assert_push_event(teams, "a2ui:messages", %{messages: _bootstrap}, 5_000)

    {:ok, launcher, _html} = live(sign_in(lead), ~p"/app")
    assert has_element?(launcher, "#launch-group-field #launch-field_board")
  end

  test "someone its door is closed to sees none of it, and is sent to the launcher" do
    other = tenant!()

    {:ok, launcher, _html} = live(sign_in(other), ~p"/app")
    refute has_element?(launcher, "#nav-field_menu")
    refute has_element?(launcher, "#launch-group-field")

    assert {:error, {:redirect, %{to: "/app", flash: flash}}} =
             live(sign_in(other), "/field/board")

    assert flash["error"] == "Field board is for field leads."
  end

  test "a door that goes wrong, or that nobody declared, is closed here too" do
    person = person!("faulty")

    capture_log(fn ->
      for {FaultyExtension, surfaces} <- Surfaces.extensions(), surface <- surfaces do
        assert {:error, {:redirect, %{to: "/app"}}} = live(sign_in(person), surface.path)
      end
    end)
  end

  test "a flag that is off closes the page behind an open door" do
    assert {:error, {:redirect, %{to: "/app", flash: flash}}} =
             live(sign_in(field_lead!()), "/field/trial")

    assert flash["error"] == "Field trial is for field leads who have it turned on."
  end

  test "a door that says :no_route answers 404" do
    assert_raise AshEnterpriseWeb.SurfaceDoor.Unrouted, fn ->
      live(sign_in(field_lead!()), "/field/vault")
    end
  end

  test "nobody signed in is sent to sign in" do
    for {_extension, surfaces} <- Surfaces.extensions(), surface <- surfaces do
      assert {:error, {:redirect, %{to: "/sign-in"}}} = live(build_conn(), surface.path)
    end
  end

  test "every route of an extension is one of its surfaces, in its own live session" do
    sessions =
      for %{path: path, metadata: %{phoenix_live_view: {_live, _action, _opts, session}}} <-
            Phoenix.Router.routes(AshEnterpriseWeb.Router),
          do: {session.name, path}

    for {extension, surfaces} <- Surfaces.extensions() do
      routed = for {^extension, path} <- sessions, do: path
      assert Enum.sort(routed) == surfaces |> Enum.map(& &1.path) |> Enum.sort()
    end
  end

  describe "the skin" do
    test "is on the extension's pages" do
      conn = sign_in(field_lead!())

      for path <- ["/field/board", "/field/teams"] do
        tag = html_tag(conn, path)
        assert tag =~ ~s(data-skin="field")
        assert tag =~ ~s(data-default-theme="light")
      end

      assert FieldExtension.skin() == {"field", "light"}
    end

    test "is on no page of this application's, signed in or out" do
      conn = sign_in(field_lead!())

      for {conn, path} <- [{conn, "/app"}, {conn, "/app/teams"}, {build_conn(), "/sign-in"}] do
        tag = html_tag(conn, path)
        refute tag =~ "data-skin"
        refute tag =~ "data-default-theme"
      end
    end

    test "never comes from the request" do
      conn =
        field_lead!()
        |> sign_in()
        |> put_req_header("x-skin", "other")
        |> put_req_cookie("skin", "other")
        |> Plug.Conn.put_session("skin", "other")

      refute html_tag(conn, "/app?skin=other&data-skin=other") =~ "data-skin"
      assert html_tag(conn, "/field/board?skin=other") =~ ~s(data-skin="field")
    end
  end
end
