defmodule AshBrowserTests.Fixture.SecondSurfaces do
  @moduledoc false
  # The second app's surfaces (`AshBrowserTests.Fixture.SecondApp`): none is
  # drawn with A2UI.
  @behaviour AshJourneys.SurfaceRegistry

  @impl true
  def surface(:item), do: %{ui: nil}
  def surface(_id), do: nil
end

defmodule AshBrowserTests.Fixture.AppPersonas do
  @moduledoc false
  # A persona's actor is its role, in both apps. It signs in to the second app
  # with that app's own sign-in page, in the browser context it already has.
  @behaviour AshJourneys.Persona

  alias AshBrowserTests.Fixture.SecondApp

  @impl true
  def actor(role, _name, _bindings), do: {:ok, Atom.to_string(role)}

  @impl true
  def sign_in(conn, %{actor: actor}, :second) do
    {:ok, Fluffy.visit(conn, SecondApp.url() <> "/sign-in?as=" <> URI.encode_www_form(actor))}
  end
end

defmodule AshBrowserTests.Fixture.AppWorld do
  @moduledoc false
  # A widget is the main app's (a row in the fixture's database); an item is the
  # second app's.
  @behaviour AshJourneys.World

  alias AshBrowserTests.Fixture.SecondApp
  alias AshBrowserTests.Fixture.Widget

  @impl true
  def seed(world, _opts) do
    {:ok,
     Map.new(world.bind, fn
       {binding, {:item, title}} ->
         {binding, SecondApp.put_item(title)}

       {binding, {:widget, name}} ->
         widget =
           Widget
           |> Ash.Changeset.for_create(:create, %{name: name})
           |> Ash.create!(authorize?: false)

         {binding, widget}
     end)}
  end

  @impl true
  def pin_timestamps(_bindings, _clock, _pins), do: :ok
end

defmodule AshBrowserTests.Fixture.SecondProbe do
  @moduledoc false
  # An item is visible once the second app has published its last change.
  @behaviour AshJourneys.Probe

  alias AshBrowserTests.Fixture.SecondApp

  @impl true
  def visible(_app, :item, %{id: id}, _context) do
    case SecondApp.item(id) do
      nil ->
        {:error, :no_such_item}

      %{visible_at: nil} ->
        {:pending, :unchanged}

      %{visible_at: at} ->
        if DateTime.compare(at, DateTime.utc_now()) == :gt,
          do: {:pending, :publishing},
          else: :visible
    end
  end

  @impl true
  def kinds, do: [:item]
end

defmodule AshBrowserTests.Fixture.SecondSpans do
  @moduledoc false
  # The second app's spans, as its tracing would export them: one server span
  # per request it received, under the trace id the request carried.
  @behaviour AshBrowserTests.Backend

  alias AshBrowserTests.Fixture.SecondApp
  alias AshBrowserTests.Journeys.Requests
  alias AshBrowserTests.Span

  @impl true
  def spans_for({:trace_id, trace_id}, _opts) do
    spans =
      for request <- SecondApp.requests(), request.trace_id == trace_id do
        route = Requests.route(request.path)
        {operation, type} = graphql(request)

        attributes =
          %{"http.request.method" => request.method, "http.route" => route}
          |> then(&if(operation, do: Map.put(&1, "graphql.operation.name", operation), else: &1))
          |> then(&if(type, do: Map.put(&1, "graphql.operation.type", type), else: &1))

        %Span{
          trace_id: trace_id,
          span_id: request.traceparent |> String.split("-") |> Enum.at(2),
          name: "#{request.method} #{route}",
          kind: :server,
          attributes: attributes,
          source: :second_app
        }
      end

    {:ok, spans}
  end

  def spans_for(_key, _opts), do: {:ok, []}

  defp graphql(%{path: "/graphql", body: body}), do: Requests.graphql(body, nil)
  defp graphql(_request), do: {nil, nil}
end

defmodule AshBrowserTests.Fixture.AppsHost do
  @moduledoc false
  # The fixture host, with a second app: the main app is the fixture's own
  # (`AshBrowserTests.Fixture.JourneyHost`), the second `SecondApp`, whose spans
  # are read from `SecondSpans`.
  @behaviour AshBrowserTests.Journeys.Host

  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.SecondApp

  @impl true
  defdelegate path(surface, bindings), to: JourneyHost

  @impl true
  defdelegate sign_in(conn, actor, context), to: JourneyHost

  @impl true
  defdelegate manifest_opts(locale), to: JourneyHost

  @impl true
  defdelegate mask(region), to: JourneyHost

  @impl true
  def app(:main), do: nil

  def app(:second),
    do: %{origin: SecondApp.url(), backend: [backend: AshBrowserTests.Fixture.SecondSpans]}

  @impl true
  def url(:second, :item, %{item: item}), do: "#{SecondApp.url()}/items/#{item.id}"
end

defmodule AshBrowserTests.Fixture.AppJourneys do
  @moduledoc false
  # Journeys over two apps: the fixture's A2UI app (`:main`) and a second app
  # addressed by DOM anchors (`:second`). The tests run them by hand.
  use AshJourneys.Journeys,
    apps: [
      main: [surfaces: AshBrowserTests.Fixture.JourneySurfaces],
      second: [
        surfaces: AshBrowserTests.Fixture.SecondSurfaces,
        anchors:
          {AshJourneys.Anchors.Dom, manifest: "test/support/fixture/anchors/second_app.json"}
      ]
    ],
    default_app: :main,
    personas: AshBrowserTests.Fixture.AppPersonas,
    world: AshBrowserTests.Fixture.AppWorld,
    probe: AshBrowserTests.Fixture.SecondProbe

  journey :renew_an_item_in_the_second_app do
    version(1)
    kind(:how_to)
    title("Renew an item in the second app")
    goal("The item is renewed in the second app and shows as done.")
    outcome("The second app answered both requests, and the change was published.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}, item: {:item, "Kettle"}])

    step :sees_the_widgets, as: :admin do
      open(:widgets)
      say("The admin starts in the main app.")
      expect(trace: [:live_mount, {:ash_action, :read}])
    end

    step :renews_the_item, as: :admin, in: :second do
      open(:item, item: :item)
      say("In the second app, the admin renames the item, marks it done and saves it.")
      fill("item.title", with: "Renewed kettle")
      select("item.status", option: "done")
      click("item.save")

      expect(
        request: [{:graphql, "UpdateItem", :mutation}, {:http, :patch, "/api/items/:id"}],
        text: [{"item.saved", "Saved"}]
      )

      expect(row: {"items.row", on: :item, text: ["Renewed kettle", "Done"]})
    end

    step :sees_it_published, as: :admin do
      await(visible: {:item, :item}, within: 5_000)
      open(:widgets)
      say("Back in the main app, the change has been published.")
      expect(lands_on: :widgets)
    end
  end

  journey :expects_a_request_never_made do
    version(1)
    kind(:how_to)
    title("Expects a request never made")
    goal("The step fails: nothing was saved.")
    outcome("The item is unchanged.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Teapot"}])

    step :types_and_leaves, as: :admin, in: :second do
      open(:item, item: :item)
      say("The admin types a title and never saves it.")
      fill("item.title", with: "Unsaved teapot")
      expect(request: {:graphql, "UpdateItem", :mutation})
    end
  end

  journey :clicks_an_anchor_never_drawn do
    version(1)
    kind(:how_to)
    title("Clicks an anchor never drawn")
    goal("The step fails before it acts: its anchor is not on the page.")
    outcome("The item is unchanged.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Mug"}])

    step :archives, as: :admin, in: :second do
      open(:item, item: :item)
      say("The admin archives the item.")
      fill("item.title", with: "Archived mug")
      click("item.archive")
      expect(text: {"item.saved", "Saved"})
    end
  end

  journey :awaits_a_change_never_made do
    version(1)
    kind(:how_to)
    title("Awaits a change never made")
    goal("The step errors: the item never becomes visible.")
    outcome("The item is unchanged.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Jug"}])

    step :waits, as: :admin do
      open(:widgets)
      say("The admin waits for a change nobody made.")
      await(visible: {:item, :item}, within: 300)
      expect(lands_on: :widgets)
    end
  end
end

defmodule AshBrowserTests.Fixture.ScopedJourneys do
  @moduledoc false
  # Journeys over the second app addressed by a format 2 manifest, whose item
  # page repeats a test id in two sections: each anchor of a repeated test id
  # has a scope, and a journey names it as `scope/id`. The tests run them by hand.
  use AshJourneys.Journeys,
    apps: [
      main: [surfaces: AshBrowserTests.Fixture.JourneySurfaces],
      second: [
        surfaces: AshBrowserTests.Fixture.SecondSurfaces,
        anchors:
          {AshJourneys.Anchors.Dom,
           manifest: "test/support/fixture/anchors/second_app_scoped.json"}
      ]
    ],
    default_app: :main,
    personas: AshBrowserTests.Fixture.AppPersonas,
    world: AshBrowserTests.Fixture.AppWorld,
    probe: AshBrowserTests.Fixture.SecondProbe

  journey :clears_one_section do
    version(1)
    kind(:how_to)
    title("Clears one section")
    goal("Only the tags section is cleared.")
    outcome("The notes keep their text.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Kettle"}])

    step :clears_the_tags, as: :admin, in: :second do
      open(:item, item: :item)
      say("The admin writes a note and a tag, then clears the tags.")
      fill("item-notes/section.text", with: "Bring the lid")
      fill("item-tags/section.text", with: "kitchen")
      click("item-tags/section.clear")
      expect(text: [{"item-notes/section.text", "Bring the lid"}, {"item.title", "Kettle"}])
    end
  end

  journey :clicks_an_unscoped_repeat do
    version(1)
    kind(:how_to)
    title("Clicks an unscoped repeat")
    goal("The step fails before it acts: its anchor finds two buttons.")
    outcome("Nothing is cleared.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Pan"}])

    step :clears, as: :admin, in: :second do
      open(:item, item: :item)
      say("The admin clears a section, without saying which.")
      fill("item.title", with: "Cleared pan")
      click("any.clear")
      expect(text: {"item.title", "Cleared pan"})
    end
  end

  journey :clicks_in_a_scope_never_drawn do
    version(1)
    kind(:how_to)
    title("Clicks in a scope never drawn")
    goal("The step fails before it acts: its anchor's scope is not on the page.")
    outcome("Nothing is cleared.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Pot"}])

    step :clears_the_history, as: :admin, in: :second do
      open(:item, item: :item)
      say("The admin clears the history section.")
      fill("item.title", with: "Cleared pot")
      click("item-history/section.clear")
      expect(text: {"item.title", "Cleared pot"})
    end
  end

  journey :reads_an_unscoped_repeat do
    version(1)
    kind(:how_to)
    title("Reads an unscoped repeat")
    goal("The step fails: its text anchor finds two fields.")
    outcome("Nothing is read.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:item, "Cup"}])

    step :reads, as: :admin, in: :second do
      open(:item, item: :item)
      say("The admin reads a section, without saying which.")
      expect(text: {"any.text", "anything"})
    end
  end
end
