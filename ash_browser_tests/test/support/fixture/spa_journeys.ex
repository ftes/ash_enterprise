defmodule AshBrowserTests.Fixture.SpaSurfaces do
  @moduledoc false
  # The single-page app's surfaces (`AshBrowserTests.Fixture.SpaApp`): none is
  # drawn with A2UI.
  @behaviour AshJourneys.SurfaceRegistry

  @impl true
  def surface(id) when id in [:item, :details], do: %{ui: nil}
  def surface(_id), do: nil
end

defmodule AshBrowserTests.Fixture.SpaWorld do
  @moduledoc false
  # A widget is the main app's; each kind of item is the single-page app's, set
  # up the way its kind says.
  @behaviour AshJourneys.World

  alias AshBrowserTests.Fixture.SpaApp
  alias AshBrowserTests.Fixture.Widget

  @impl true
  def seed(world, _opts) do
    {:ok,
     Map.new(world.bind, fn
       {binding, {:widget, name}} ->
         widget =
           Widget
           |> Ash.Changeset.for_create(:create, %{name: name})
           |> Ash.create!(authorize?: false)

         {binding, widget}

       {binding, {kind, title}} ->
         {binding, item(kind, title)}
     end)}
  end

  defp item(:spa_item, title), do: SpaApp.put_item(title)

  defp item(:spa_item_cut_off, title) do
    item = SpaApp.put_item(title)
    SpaApp.drop_loads(item, 1)
    item
  end

  defp item(:spa_item_cut_off_twice, title) do
    item = SpaApp.put_item(title)
    SpaApp.drop_loads(item, 2)
    item
  end

  defp item(:spa_item_that_never_boots, title), do: SpaApp.put_item(title, boots: false)

  # Its shared cookie comes late, so its first step outlives a short session.
  defp item(:spa_item_slow_cookie, title), do: SpaApp.put_item(title, cookie_ms: 1_500)

  @impl true
  def pin_timestamps(_bindings, _clock, _pins), do: :ok
end

defmodule AshBrowserTests.Fixture.SpaSessions do
  @moduledoc false
  # A session provider whose answers a test plans (`plan/1`): each a lifetime in
  # ms, for a session the app mints then, or `{:error, reason}`. It records each
  # session it gave, so a test can look for its values where they must not be.
  @behaviour AshBrowserTests.Journeys.SessionProvider

  alias AshBrowserTests.Fixture.SpaApp
  alias AshBrowserTests.Journeys.Session

  # A child spec for `start_supervised!/1`, so the plan ends with its test.
  def plan(answers) do
    %{
      id: __MODULE__,
      start:
        {Agent, :start_link,
         [fn -> %{answers: answers, given: [], asked: 0} end, [name: __MODULE__]]}
    }
  end

  def given, do: Agent.get(__MODULE__, &Enum.reverse(&1.given))
  def asked, do: Agent.get(__MODULE__, & &1.asked)

  @impl true
  def session(%{app: :spa}, _opts) do
    case Agent.get_and_update(__MODULE__, fn state ->
           {List.first(state.answers),
            %{state | answers: Enum.drop(state.answers, 1), asked: state.asked + 1}}
         end) do
      {:error, reason} ->
        {:error, reason}

      ttl when is_integer(ttl) ->
        minted = SpaApp.mint(ttl)
        Agent.update(__MODULE__, &%{&1 | given: [minted | &1.given]})

        {:ok,
         %Session{
           cookies: [%{name: "spa_auth", value: minted.cookie, url: SpaApp.url()}],
           local_storage: [%{origin: SpaApp.origin(), name: "spa.token", value: minted.token}],
           expires_at: minted.expires_at
         }}

      nil ->
        {:error, "no answer planned"}
    end
  end
end

defmodule AshBrowserTests.Fixture.SpaHost do
  @moduledoc false
  # The fixture host with the single-page app as its second app. The app's
  # description is the default below, with whatever a test puts over it
  # (`put_spa/1`).
  @behaviour AshBrowserTests.Journeys.Host

  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.SpaApp
  alias AshBrowserTests.Fixture.SpaSessions

  def put_spa(overrides), do: :persistent_term.put({__MODULE__, :spa}, overrides)
  def reset_spa, do: :persistent_term.erase({__MODULE__, :spa})

  @impl true
  defdelegate path(surface, bindings), to: JourneyHost

  @impl true
  defdelegate sign_in(conn, actor, context), to: JourneyHost

  @impl true
  defdelegate manifest_opts(locale), to: JourneyHost

  @impl true
  def app(:main), do: nil

  def app(:spa) do
    Map.merge(
      %{
        origin: SpaApp.url(),
        boot: [request: {:http, :get, "/api/me"}, within: 10_000],
        cookie: [name: "spa_shared", within: 10_000],
        navigation: :in_app,
        network_retries: 1,
        session: {SpaSessions, []},
        session_refresh_ms: 0
      },
      :persistent_term.get({__MODULE__, :spa}, %{})
    )
  end

  @impl true
  def url(:spa, :item, %{item: item}), do: "#{SpaApp.url()}/items/#{item.id}"
  def url(:spa, :details, %{item: item}), do: "#{SpaApp.url()}/items/#{item.id}/details"
end

defmodule AshBrowserTests.Fixture.SpaJourneys do
  @moduledoc false
  # Journeys over the single-page app, signed in by a session provider. The
  # tests run them by hand.
  use AshJourneys.Journeys,
    apps: [
      main: [surfaces: AshBrowserTests.Fixture.JourneySurfaces],
      spa: [
        surfaces: AshBrowserTests.Fixture.SpaSurfaces,
        anchors: {AshJourneys.Anchors.Dom, manifest: "test/support/fixture/anchors/spa_app.json"}
      ]
    ],
    default_app: :main,
    personas: AshBrowserTests.Fixture.AppPersonas,
    world: AshBrowserTests.Fixture.SpaWorld

  journey :walks_the_spa do
    version(1)
    kind(:how_to)
    title("Walks the single-page app")
    goal("The item and its details are shown.")
    outcome("One page load; the details are reached inside the app.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:spa_item, "Kettle"}])

    step :opens_the_item, as: :admin, in: :spa do
      open(:item, item: :item)
      say("The admin opens the item.")
      expect(text: {"spa.title", "Kettle"})
    end

    step :opens_its_details, as: :admin, in: :spa do
      open(:details, item: :item)
      say("Then its details.")
      expect(text: {"spa.details", "Details of Kettle"})
    end
  end

  journey :walks_the_spa_over_a_broken_network do
    version(1)
    kind(:how_to)
    title("Walks the single-page app over a broken network")
    goal("The item is shown, after its first load was cut off.")
    outcome("The load was made again.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:spa_item_cut_off, "Teapot"}])

    step :opens_the_item, as: :admin, in: :spa do
      open(:item, item: :item)
      say("The admin opens the item.")
      expect(text: {"spa.title", "Teapot"})
    end
  end

  journey :walks_the_spa_over_a_dead_network do
    version(1)
    kind(:how_to)
    title("Walks the single-page app over a dead network")
    goal("The item is never shown: every load is cut off.")
    outcome("The step errors once its retries are spent.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:spa_item_cut_off_twice, "Jug"}])

    step :opens_the_item, as: :admin, in: :spa do
      open(:item, item: :item)
      say("The admin opens the item.")
      expect(text: {"spa.title", "Jug"})
    end
  end

  journey :opens_an_app_that_never_boots do
    version(1)
    kind(:how_to)
    title("Opens an app that never boots")
    goal("The step errors: the app never boots.")
    outcome("Nothing is shown.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:spa_item_that_never_boots, "Mug"}])

    step :opens_the_item, as: :admin, in: :spa do
      open(:item, item: :item)
      say("The admin opens the item.")
      expect(text: {"spa.title", "Mug"})
    end
  end

  journey :outlives_its_session do
    version(1)
    kind(:how_to)
    title("Outlives its session")
    goal("The details are shown with a fresh session.")
    outcome("The first session expired during the first step.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:spa_item_slow_cookie, "Pan"}])

    step :opens_the_item, as: :admin, in: :spa do
      open(:item, item: :item)
      say("The admin opens the item.")
      expect(text: {"spa.title", "Pan"})
    end

    step :opens_its_details, as: :admin, in: :spa do
      open(:details, item: :item)
      say("Then its details, after the first session has expired.")
      expect(text: {"spa.details", "Details of Pan"})
    end
  end

  journey :reads_the_session_back do
    version(1)
    kind(:how_to)
    title("Reads the session back")
    goal("The step fails: the page shows the session, not what it expects.")
    outcome("Nothing of the session is written.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [item: {:spa_item, "Cup"}])

    step :reads_the_debug_line, as: :admin, in: :spa do
      open(:item, item: :item)
      say("The admin reads the debug line.")
      expect(text: {"spa.debug", "nothing at all"})
    end
  end
end
