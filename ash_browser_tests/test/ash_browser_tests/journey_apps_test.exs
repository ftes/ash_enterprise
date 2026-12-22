defmodule AshBrowserTests.JourneyAppsTest do
  @moduledoc false
  # A journey over two apps, in a real browser: the fixture's A2UI app and a
  # second app with no A2UI, served by `AshBrowserTests.Fixture.SecondApp` on a
  # port of its own and addressed by DOM anchors. One persona walks both in one
  # browser context.
  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Fixture.AppJourneys
  alias AshBrowserTests.Fixture.AppsHost
  alias AshBrowserTests.Fixture.ScopedJourneys
  alias AshBrowserTests.Fixture.SecondApp
  alias AshBrowserTests.Journeys
  alias AshBrowserTests.Journeys.Candidates
  alias AshBrowserTests.Journeys.Requests
  alias AshJourneys.Approval
  alias AshJourneys.Lock
  alias AshJourneys.Manifest
  alias AshJourneys.Run

  doctest AshBrowserTests.Journeys.Requests

  @moduletag screenshot: false
  @moduletag timeout: 180_000

  defp dir(%Manifest{} = manifest),
    do: Run.candidate_dir(File.cwd!(), manifest.run_id, manifest.journey, manifest.locale)

  defp written(journey) do
    path =
      File.cwd!()
      |> Run.candidate_dir(Candidates.run_id(), Atom.to_string(journey), "en")
      |> Path.join(Manifest.file_name())

    {:ok, manifest} = Manifest.read(path)
    manifest
  end

  defp approval_problems(manifest) do
    {:ok, declared} = Lock.declared([AppJourneys])
    {:ok, lock} = Lock.read(Path.join(File.cwd!(), "tmp/no-lock"))

    candidate = %{
      journey: manifest.journey,
      locale: manifest.locale,
      dir: dir(manifest),
      manifest: manifest
    }

    Approval.check(candidate, declared, lock)
  end

  describe "a journey over two apps" do
    @tag browser_context_opts: Journeys.framing("en"), har: true
    test "walks both in one context, with its requests, their spans and an await", context do
      manifest =
        Journeys.run!(AppsHost, {AppJourneys, :renew_an_item_in_the_second_app, "en"}, context)

      assert manifest.status == :passed
      assert [main, second, published] = manifest.steps

      # The step on the second app made both requests the journey expects, each
      # matched to its node in the IR, answered, and read off the network.
      assert main.requests == []

      assert [graphql, patch] =
               Enum.filter(second.requests, &(&1["method"] in ["POST", "PATCH"]))

      assert %{
               "app" => "second",
               "method" => "POST",
               "route" => "/graphql",
               "operation" => "UpdateItem",
               "operation_type" => "mutation",
               "status" => 200,
               "source" => "network",
               "node" => graphql_node
             } = graphql

      assert %{
               "app" => "second",
               "route" => "/api/items/:id",
               "status" => 200,
               "source" => "network",
               "node" => patch_node
             } = patch

      assert is_number(graphql["duration_ms"]) and graphql["duration_ms"] >= 0

      # The manifest names the server span that answered each expected request,
      # in the request's own trace, so a reader can tell it from a capture alone.
      assert %{"trace_id" => trace, "server" => %{"trace_id" => trace, "span_id" => span}} =
               graphql

      assert trace =~ ~r/\A[0-9a-f]{32}\z/ and span =~ ~r/\A[0-9a-f]{16}\z/
      assert %{"server" => %{"trace_id" => patch_trace}, "trace_id" => patch_trace} = patch

      ir =
        AshJourneys.Ir.build(
          AshJourneys.Info.journey!(AppJourneys, manifest.journey |> String.to_existing_atom())
        )

      body = Enum.find(ir["steps"], &(&1["name"] == "renews_the_item"))["body"]
      assert Enum.at(body, graphql_node)["operation"] == "UpdateItem"
      assert Enum.at(body, patch_node)["route"] == "/api/items/:id"

      # The await measured the publication it waited for.
      assert [
               %{
                 "kind" => "item",
                 "binding" => "item",
                 "app" => "main",
                 "status" => "visible",
                 "within" => 5_000,
                 "waited_ms" => waited
               }
             ] = published.awaits

      assert waited <= 5_000

      # The second app received the trace context, and the step and the run in
      # its baggage; the item really changed.
      [received] =
        Enum.filter(
          SecondApp.requests(),
          &(&1.trace_id != nil and &1.path == "/graphql" and
              &1.json["variables"]["title"] == "Renewed kettle")
        )

      assert received.headers["baggage"] ==
               "journey.step=02-renews_the_item,journey.run=#{manifest.run_id}"

      assert received.headers["cookie"] =~ "second_session=admin"

      # The redacted HAR beside the manifest.
      assert %{file: "requests.har", sha256: sha256} = manifest.har
      har = File.read!(Path.join(dir(manifest), "requests.har"))
      assert :crypto.hash(:sha256, har) |> Base.encode16(case: :lower) == sha256
      refute har =~ "second_session"
      refute har =~ "Renewed kettle"
      assert %{"log" => %{"entries" => [_ | _] = entries}} = Jason.decode!(har)
      assert Enum.all?(entries, &(&1["comment"] == "02-renews_the_item"))

      assert approval_problems(manifest) == []
    end
  end

  describe "a journey over two apps that does not pass" do
    @tag browser_context_opts: Journeys.framing("en")
    test "a request the step never made fails it, naming what it made", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(AppsHost, {AppJourneys, :expects_a_request_never_made, "en"}, context)
        end

      assert error.message =~
               "step 01-types_and_leaves (as admin): expect request GraphQL mutation UpdateItem: " <>
                 "the step made no such request"

      manifest = written(:expects_a_request_never_made)
      assert [%{status: :failed, requests: []}] = manifest.steps

      assert Enum.any?(
               approval_problems(manifest),
               &(&1 =~ "expects GraphQL mutation UpdateItem but recorded no such request")
             )
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an anchor that does not render fails the step before it acts", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(AppsHost, {AppJourneys, :clicks_an_anchor_never_drawn, "en"}, context)
        end

      assert error.message =~
               ~s|app second, surface item: the anchors "item.archive" did not render|

      # Nothing acted: the title was never typed over.
      [item] = for {_id, %{title: "Mug"} = item} <- items(), do: item
      assert item.title == "Mug"
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an await that times out errors the step, and records the measurement", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(AppsHost, {AppJourneys, :awaits_a_change_never_made, "en"}, context)
        end

      assert error.message =~ "await item item within 300 ms: not visible after"
      assert error.message =~ "(stalled at unchanged)"

      manifest = written(:awaits_a_change_never_made)
      assert manifest.status == :errored

      assert [
               %{
                 status: :errored,
                 awaits: [%{"status" => "timeout", "stalled_at" => "unchanged"}]
               }
             ] =
               manifest.steps
    end
  end

  describe "a page that repeats a test id in two sections" do
    # `ScopedJourneys` reads a format 2 manifest: each anchor of a repeated test
    # id has a scope, and the runner looks for it only inside that scope.

    @tag browser_context_opts: Journeys.framing("en")
    test "a scoped anchor acts on the element inside its scope", context do
      manifest = Journeys.run!(AppsHost, {ScopedJourneys, :clears_one_section, "en"}, context)

      assert manifest.status == :passed
      assert [%{status: :passed}] = manifest.steps
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an unscoped anchor that finds two elements fails the step before it acts", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(AppsHost, {ScopedJourneys, :clicks_an_unscoped_repeat, "en"}, context)
        end

      assert error.message =~
               ~s|app second, surface item: the anchor "any.clear" matches 2 elements; | <>
                 "give it a scope in the manifest so it names one"

      [item] = for {_id, %{title: "Pan"} = item} <- items(), do: item
      assert item.title == "Pan"
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an anchor whose scope is not on the page fails the step before it acts", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(AppsHost, {ScopedJourneys, :clicks_in_a_scope_never_drawn, "en"}, context)
        end

      assert error.message =~
               ~s|app second, surface item: the anchor "item-history/section.clear": | <>
                 ~s|its scope "item-history" is not on the page|
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a text expectation never reads the first of several elements", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(AppsHost, {ScopedJourneys, :reads_an_unscoped_repeat, "en"}, context)
        end

      assert error.message =~ "matches 2 elements, never read as one"
    end
  end

  describe "request capture" do
    # The page's own record of its requests catches what the network side does
    # not see: here, a context whose route is gone.
    @tag browser_context_opts: Journeys.framing("en")
    test "falls back to the page's record of its requests", %{conn: conn} do
      app = %{
        name: :second,
        api_origins: [SecondApp.url()],
        graphql_paths: ["/graphql"],
        trace?: true
      }

      pid = Requests.start!(conn, [app], run_id: "fallback")

      :ok =
        Playwright.BrowserContext.unroute_all(
          Fluffy.unwrap_and_return(conn, &Playwright.Page.context/1)
        )

      conn = Fluffy.visit(conn, SecondApp.url() <> "/sign-in?as=admin")
      :ok = Requests.step(pid, conn, "01-fallback")
      item = SecondApp.put_item("Ladle")

      {:ok, 200} =
        Playwright.Frame.evaluate(
          AshBrowserTests.Settle.ids(conn).frame_id,
          """
          (id) => fetch(`/api/items/${id}`, {method: "PATCH",
            headers: {"content-type": "application/json"}, body: JSON.stringify({status: "done"})})
            .then((r) => r.status)
          """,
          item.id
        )

      assert [request] = Requests.take(pid, conn, true)

      assert %{
               app: :second,
               method: "PATCH",
               route: "/api/items/:id",
               status: 200,
               source: :page,
               trace_id: nil
             } = request
    end
  end

  test "a route names its ids" do
    assert Requests.route("/items/12/notes/0b9a6e1c-1f6c-4a53-9d7c-6a4f3b8f2e10/v2") ==
             "/items/:id/notes/:uuid/v2"
  end

  test "a request's manifest entry names no server span it cannot name" do
    trace = "4bf92f3577b34da6a3ce929d0e0e4736"

    request = %{
      app: :main,
      method: "POST",
      route: "/graphql",
      source: :network,
      operation: nil,
      operation_type: nil,
      status: 200,
      trace_id: trace
    }

    # Captured only: the trace it carried, and no server span.
    entry = Requests.manifest_entry(request)
    assert entry["trace_id"] == trace
    refute Map.has_key?(entry, "server")

    # Ids that are not W3C ids are left out rather than recorded.
    for server <- [
          %{trace_id: "deadbeef", span_id: "00f067aa0ba902b7"},
          %{trace_id: trace, span_id: "send"},
          %{trace_id: trace, span_id: "0000000000000000"},
          %{trace_id: String.upcase(trace), span_id: "00f067aa0ba902b7"}
        ] do
      refute Map.has_key?(Requests.manifest_entry(Map.put(request, :server, server)), "server")
    end

    refute Map.has_key?(
             Requests.manifest_entry(%{request | trace_id: String.duplicate("0", 32)}),
             "trace_id"
           )
  end

  test "a GraphQL request is named by its operation" do
    assert Requests.graphql(
             ~s|{"operationName":"Items","query":"query Items { items { id } }"}|,
             nil
           ) ==
             {"Items", "query"}

    assert Requests.graphql(~s|{"query":"{ items { id } }"}|, nil) == {nil, nil}
    assert Requests.graphql(nil, "query=query%20Me%20%7B%20me%20%7D") == {"Me", "query"}
    assert Requests.graphql("not json", nil) == {nil, nil}
  end

  describe "the apps a run walks" do
    alias AshBrowserTests.Journeys.Apps

    defp journey, do: AshJourneys.Info.journey!(AppJourneys, :renew_an_item_in_the_second_app)

    test "are the default app and every app a step walks, as the host describes them" do
      apps = Apps.resolve!(AppsHost, AppJourneys, journey())

      assert %{main: main, second: second} = apps
      assert main.default? and main.api_origins == [] and main.backend == nil
      assert second.api_origins == [SecondApp.url()]
      assert second.graphql_paths == ["/graphql"] and second.trace?
      refute Apps.ignore_https_errors?(apps)
      refute Apps.a2ui?(second)
    end

    test "an app served over HTTPS with an untrusted certificate makes every context ignore it" do
      apps = Apps.resolve!(__MODULE__.HttpsHost, AppJourneys, journey())

      assert apps.second.origin == "https://127.0.0.1:4443"
      assert apps.second.api_origins == ["https://127.0.0.1:4444"]
      assert Apps.ignore_https_errors?(apps)
    end

    test "a host that cannot open or describe an app fails the run, naming what it lacks" do
      assert_raise ArgumentError, ~r/implements no url\/3, so app :second cannot be walked/, fn ->
        Apps.resolve!(__MODULE__.NoUrlHost, AppJourneys, journey())
      end

      assert_raise ArgumentError,
                   ~r/origin "https:\/\/127.0.0.1\/second" is not a scheme, host and port/,
                   fn ->
                     Apps.resolve!(__MODULE__.PathHost, AppJourneys, journey())
                   end
    end

    test "a row anchor is found by its key" do
      locator = %{testid: "item-row", key_attribute: "data-key"}

      assert Apps.row_selector(locator, "42") ==
               ~s|internal:testid=[data-testid="item-row"s] >> internal:and="[data-key=\\"42\\"]"|

      assert Apps.selector(%{role: "button", name: ~s|Say "hi"|}) ==
               ~s|internal:role=button[name="Say \\"hi\\""s]|
    end

    test "a scoped anchor is looked for inside each test id of its scope, outermost first" do
      assert Apps.selector(%{testid: "section-clear", scope: ["item-page", "item-notes"]}) ==
               ~s|internal:testid=[data-testid="item-page"s] >> | <>
                 ~s|internal:testid=[data-testid="item-notes"s] >> | <>
                 ~s|internal:testid=[data-testid="section-clear"s]|

      assert Apps.selector(%{role: "button", name: "Clear", scope: ["item-notes"]}) ==
               ~s|internal:testid=[data-testid="item-notes"s] >> internal:role=button[name="Clear"s]|

      assert Apps.row_selector(
               %{testid: "item-row", key_attribute: "data-key", scope: ["a"]},
               "7"
             ) ==
               ~s|internal:testid=[data-testid="a"s] >> internal:testid=[data-testid="item-row"s] >> | <>
                 ~s|internal:and="[data-key=\\"7\\"]"|
    end

    test "a format 1 manifest still loads, and its anchors resolve with no scope" do
      apps = Apps.resolve!(AppsHost, AppJourneys, journey())
      manifest = "test/support/fixture/anchors/second_app.json" |> File.read!() |> Jason.decode!()

      assert manifest["format"] == 1
      assert Apps.locator!(apps.second, :item, "item.title", "en") == %{testid: "item-title"}

      assert Apps.selector!(apps.second, :item, "item.title", "en") ==
               ~s|internal:testid=[data-testid="item-title"s]|
    end

    test "a format 2 anchor resolves with its scope; a shared id named alone does not" do
      journey = AshJourneys.Info.journey!(ScopedJourneys, :clears_one_section)
      apps = Apps.resolve!(AppsHost, ScopedJourneys, journey)

      assert Apps.locator!(apps.second, :item, "item-tags/section.clear", "en") ==
               %{testid: "section-clear", scope: ["item-tags"]}

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Apps.locator!(apps.second, :item, "section.clear", "en")
        end

      assert error.message =~ ~s|"section.clear" names 3 anchors of surface :item|
    end

    test "a preflight says each anchor's problem" do
      assert Apps.describe_problems([
               {"a", :missing},
               {"b", {:matches, 3}},
               {"c", :missing},
               {"d/e", {:scope_absent, "d"}}
             ]) ==
               ~s|the anchors "a", "c" did not render; | <>
                 ~s|the anchor "b" matches 3 elements; give it a scope in the manifest so it names one; | <>
                 ~s|the anchor "d/e": its scope "d" is not on the page|
    end
  end

  defp items, do: Agent.get(SecondApp.Store, & &1)
end

defmodule AshBrowserTests.JourneyAppsTest.HttpsHost do
  @moduledoc false
  @behaviour AshBrowserTests.Journeys.Host
  defdelegate path(surface, bindings), to: AshBrowserTests.Fixture.JourneyHost
  defdelegate sign_in(conn, actor, context), to: AshBrowserTests.Fixture.JourneyHost
  defdelegate manifest_opts(locale), to: AshBrowserTests.Fixture.JourneyHost
  def app(:main), do: nil

  def app(:second),
    do: %{
      origin: "https://127.0.0.1:4443",
      api_origins: ["https://127.0.0.1:4444/"],
      ignore_https_errors: true
    }

  def url(:second, :item, _bindings), do: "https://127.0.0.1:4443/items/1"
end

defmodule AshBrowserTests.JourneyAppsTest.NoUrlHost do
  @moduledoc false
  @behaviour AshBrowserTests.Journeys.Host
  defdelegate path(surface, bindings), to: AshBrowserTests.Fixture.JourneyHost
  defdelegate sign_in(conn, actor, context), to: AshBrowserTests.Fixture.JourneyHost
  defdelegate manifest_opts(locale), to: AshBrowserTests.Fixture.JourneyHost
  def app(:main), do: nil
  def app(:second), do: %{origin: "http://127.0.0.1:4443"}
end

defmodule AshBrowserTests.JourneyAppsTest.PathHost do
  @moduledoc false
  @behaviour AshBrowserTests.Journeys.Host
  defdelegate path(surface, bindings), to: AshBrowserTests.Fixture.JourneyHost
  defdelegate sign_in(conn, actor, context), to: AshBrowserTests.Fixture.JourneyHost
  defdelegate manifest_opts(locale), to: AshBrowserTests.Fixture.JourneyHost
  def app(:main), do: nil
  def app(:second), do: %{origin: "https://127.0.0.1/second"}
  def url(:second, :item, _bindings), do: "https://127.0.0.1/second/items/1"
end
