defmodule AshEnterpriseWeb.WorldsLiveTest do
  @moduledoc """
  An address that names a world (`?world=<ref>`, ADR 0080): the page that reads worlds shows
  that scenario, acts in it and forks it under its own address; every other address of the
  application answers that it only shows the live records, and shows none
  (`AshEnterpriseWeb.WorldAddress`). SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Planning.TestKit
  use AshEnterpriseWeb.LiveSettled

  alias AshA2ui.Info
  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.CheckPipeline
  alias AshEnterprise.{Surfaces, Worlds}
  alias AshEnterpriseWeb.A2ui.PlanningUI
  alias AshEnterpriseWeb.Router

  setup %{conn: conn} do
    publish_requirements!()
    w = world!()
    task!(w, "write", 60)
    {run, _payload} = solved!(w)
    :ok = CheckPipeline.process(run)
    [live] = Planning.list_planning_candidates!(w.aopts)
    scenario = scenario!(w, "winter")

    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(w.admin.user)

    conn =
      conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)

    %{conn: conn, w: w, live: live, scenario: scenario}
  end

  # What the page was last sent, as text.
  defp sent(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages})
    JSON.encode!(messages)
  end

  defp tell(view, name, context),
    do: render_hook(view, "a2ui:message", A2uiMessage.ash_action(PlanningUI, name, context))

  test "the planning page shows the scenario its address names, and the live ones without", ctx do
    {:ok, view, _html} = live(ctx.conn, "/app/planning?world=plan:winter")
    page = sent(view)
    assert page =~ "the scenario winter, not at the live records"
    assert page =~ ctx.scenario.id
    refute page =~ ctx.live.id

    {:ok, view, _html} = live(ctx.conn, "/app/planning")
    page = sent(view)
    assert page =~ "You are looking at the live records."
    assert page =~ ctx.live.id
  end

  # The renderer draws nothing of a page when one id is not an identifier (UAX #31).
  test "every component of the planning page has an id the renderer takes", ctx do
    for path <- ["/app/planning", "/app/planning?world=plan:winter"] do
      {:ok, view, _html} = live(ctx.conn, path)
      assert_push_event(view, "a2ui:messages", %{messages: messages})
      ids = component_ids(messages)
      assert length(ids) > 20
      assert Enum.reject(ids, &(&1 =~ ~r/\A[\p{L}_][\p{L}\p{N}_]*\z/u)) == []
    end
  end

  test "an address that opens nothing shows nothing, and never the live page", ctx do
    for ref <- ["plan:never-was", "sim:winter", "mission:1", "winter", ""] do
      {:ok, view, _html} = live(ctx.conn, "/app/planning?world=#{ref}")
      page = sent(view)
      assert page =~ "No records are shown.", ref
      refute page =~ ctx.live.id
      refute page =~ ctx.scenario.id
    end
  end

  test "what is done there stays there, and a fork opens under its own address", ctx do
    {:ok, view, _html} = live(ctx.conn, "/app/planning?world=plan:winter")
    tell(view, "invoke", %{"action" => "approve", "recordId" => ctx.scenario.id})
    assert Planning.get_planning_candidate!(ctx.scenario.id, ctx.w.aopts).disposition == :approved
    assert Planning.get_planning_candidate!(ctx.live.id, ctx.w.aopts).disposition == :proposed

    # The fork ends in a redirect from the action's task: the raw hook, then the redirect.
    Phoenix.LiveViewTest.render_hook(
      view,
      "a2ui:message",
      A2uiMessage.ash_action(PlanningUI, "fork_world", %{})
    )

    "/app/planning?world=plan%3A" <> name = assert_redirect(view, 5_000) |> elem(0)
    assert {:ok, _} = Ecto.UUID.cast(name)
    assert %{scenario_ref: ^name} = hd(Planning.my_planning_runs!(ctx.w.aopts))
  end

  test "a page reads worlds only when all it shows has rows of one", ctx do
    readable = Enum.map(Worlds.resources(), &elem(&1, 0))
    pages = Enum.filter(Surfaces.all(), & &1.worlds)
    assert pages |> Enum.map(& &1.key) |> Enum.sort() == [:explore, :planning]

    for surface <- pages do
      assert surface.live.__ash_a2ui_config__().worlds

      # A component that says `world :live` shows the same in every world. Explore's one list
      # is of types; a type with no rows of a world does not open in one (ExploreLiveTest).
      shown =
        for component <- Info.components(surface.ui),
            Map.get(component, :world) != :live,
            uniq: true,
            do: component.resource || surface.resource

      assert shown -- readable == []
    end

    assert ctx.conn
  end

  test "every other address refuses a world, with no record of it or of the live ones", ctx do
    shows_worlds = [AshEnterpriseWeb.SurfaceLive.Planning, AshEnterpriseWeb.ExploreLive]

    routes =
      for %{verb: :get, path: "/" <> _ = path} = route <- Router.__routes__(),
          browser?(path),
          view = route.metadata[:phoenix_live_view],
          is_nil(view) or elem(view, 0) not in shows_worlds,
          do: String.replace(path, ~r{[:*][a-z_0-9]+}, "x")

    assert length(routes) > 80
    assert "/app" in routes and "/app/users" in routes and "/app/explorer" in routes

    for path <- routes, ref <- ["plan:winter", "nonsense"] do
      conn = get(ctx.conn, path, %{"world" => ref})
      html = html_response(conn, 404)
      assert html =~ ~s(id="world-refused"), path
      refute html =~ ctx.w.admin.email
      refute html =~ "data-phx-main"
    end

    # The way back is the same address without the world.
    html = ctx.conn |> get("/app/users?tab=1&world=plan:winter") |> html_response(404)

    assert html
           |> LazyHTML.from_document()
           |> LazyHTML.query("#world-refused-live")
           |> LazyHTML.attribute("href") == ["/app/users?tab=1"]
  end

  test "a navigation that makes no request is refused too", ctx do
    {:ok, view, _html} = live(ctx.conn, "/app/users")

    # The browser asks for that address, and the request is answered as above.
    to = "/app/teams?world=plan:winter"
    assert {:error, {:redirect, %{to: ^to}}} = live_redirect(view, to: to)
  end

  # A page with no hook would show live records to a navigation that makes no request.
  test "every live session with a surface door refuses worlds" do
    hooks =
      for %{metadata: %{phoenix_live_view: {view, _action, _opts, session}}} <-
            Router.__routes__(),
          do: {view, Enum.map(session.extra[:on_mount] || [], &elem(&1.id, 0))}

    doors = Enum.filter(hooks, fn {_view, ids} -> AshEnterpriseWeb.SurfaceDoor in ids end)
    assert length(doors) > 80
    assert for({view, ids} <- doors, AshA2ui.World.Plug not in ids, do: view) == []
  end

  defp component_ids(%{"id" => id, "component" => name} = component)
       when is_binary(id) and is_binary(name),
       do: [id | component |> Map.values() |> component_ids()]

  defp component_ids(%{} = map), do: map |> Map.values() |> component_ids()
  defp component_ids(list) when is_list(list), do: Enum.flat_map(list, &component_ids/1)
  defp component_ids(_other), do: []

  # The pages of a person: not the JSON APIs, whose parameters are their own, and not the
  # development tools.
  defp browser?(path) do
    not String.starts_with?(path, ["/api", "/gql", "/mcp", "/legacy/mcp", "/dev", "/admin"]) and
      Phoenix.Router.route_info(Router, "GET", String.replace(path, ~r{[:*][a-z_0-9]+}, "x"), "")[
        :pipe_through
      ] == [:browser]
  end
end
