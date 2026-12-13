defmodule AshBrowserTests.Fixture.JourneySurfaces do
  @moduledoc false
  @behaviour AshJourneys.SurfaceRegistry

  # The gadgets surface with one anchor left out (`JourneyGadgetsLive`).
  @without ~w(start_create next back submit primary search apply search_read field_note)a
           |> Enum.map(&:"gadgets_without_#{&1}")

  @doc false
  def without, do: @without

  # The gizmos surface with one fault (`JourneyGizmosLive`'s `?fault=`).
  @faults ~w(no_tab hidden_sort disabled_card inert_sort inert_reveal inert_primary forgetful
             double_surface slow_read)a
  @faulty Enum.map(@faults, &:"gizmos_#{&1}")

  @doc false
  def faulty, do: @faulty

  @impl true
  def surface(:widgets), do: %{ui: AshBrowserTests.Fixture.Widget}

  def surface(id) when id in [:widgets_swapped, :widgets_doubled, :widgets_untourable],
    do: %{ui: AshBrowserTests.Fixture.Widget}

  def surface(id)
      when id in [:widgets_evidence, :widgets_evidence_huge, :widgets_evidence_double],
      do: %{ui: AshBrowserTests.Fixture.Widget}

  def surface(:gadgets), do: %{ui: AshBrowserTests.Fixture.Gadget}
  def surface(id) when id in @without, do: %{ui: AshBrowserTests.Fixture.Gadget}
  def surface(:gizmos), do: %{ui: AshBrowserTests.Fixture.Gizmo}
  def surface(id) when id in @faulty, do: %{ui: AshBrowserTests.Fixture.Gizmo}
  def surface(:whoami), do: %{ui: nil}
  def surface(:console_error), do: %{ui: nil}
  def surface(_id), do: nil
end

defmodule AshBrowserTests.Fixture.JourneyPersonas do
  @moduledoc false
  @behaviour AshJourneys.Persona

  @impl true
  def actor(role, _name, _bindings), do: {:ok, Atom.to_string(role)}
end

defmodule AshBrowserTests.Fixture.JourneyWorld do
  @moduledoc false
  # Every binding is a widget, a gadget or a gizmo, created under the name its
  # reference gives.
  @behaviour AshJourneys.World

  alias AshBrowserTests.Fixture.Gadget
  alias AshBrowserTests.Fixture.Gizmo
  alias AshBrowserTests.Fixture.Widget

  @impl true
  def seed(world, _opts) do
    {:ok,
     Map.new(world.bind, fn {binding, {kind, name}} ->
       resource =
         case kind do
           :gadget -> Gadget
           :gizmo -> Gizmo
           _widget -> Widget
         end

       record =
         resource
         |> Ash.Changeset.for_create(:create, %{name: name})
         |> Ash.create!(authorize?: false)

       {binding, record}
     end)}
  end

  @impl true
  def pin_timestamps(_bindings, _clock, _pins), do: :ok
end

defmodule AshBrowserTests.Fixture.JourneyHost do
  @moduledoc false
  @behaviour AshBrowserTests.Journeys.Host

  import ExUnit.Assertions

  require Ash.Query

  alias AshBrowserTests.Browser
  alias AshBrowserTests.Fixture.Endpoint
  alias AshBrowserTests.Fixture.Gadget

  @impl true
  def path(:widgets, _bindings), do: "/journey/widgets"
  def path(:widgets_swapped, _bindings), do: "/journey/widgets?swap=1"
  def path(:widgets_doubled, _bindings), do: "/journey/widgets?twice=1"
  def path(:widgets_untourable, _bindings), do: "/journey/widgets?untourable=1"
  def path(:widgets_evidence, _bindings), do: "/journey/widgets?evidence=1"
  def path(:widgets_evidence_huge, _bindings), do: "/journey/widgets?evidence=1&huge=1"
  def path(:widgets_evidence_double, _bindings), do: "/journey/widgets?evidence=1&double=1"
  def path(:gadgets, _bindings), do: "/journey/gadgets"
  def path(:gizmos, _bindings), do: "/journey/gizmos"
  def path(:whoami, _bindings), do: "/whoami"
  def path(:console_error, _bindings), do: "/console-error"

  def path(surface, _bindings) do
    case Atom.to_string(surface) do
      "gizmos_" <> fault -> "/journey/gizmos?fault=#{fault}"
      "gadgets_without_" <> anchor -> "/journey/gadgets?omit=#{anchor}"
    end
  end

  @impl true
  def sign_in(conn, actor, _context) do
    Browser.sign_in(conn, %{"user" => actor}, Endpoint.session_options())
  end

  @impl true
  def manifest_opts(locale), do: [catalog: :admin_v1, locale: locale]

  @impl true
  def mask(:as_of), do: "#as-of"

  # The fixture has no audit table: the test is told what the runner asked
  # about, and checks it is what the step traced and did. A test tagged
  # `audit_rows: true` is answered with the row the action changed, standing in
  # for its audit row's id.
  @impl true
  def assert_audit(correlation_id, acted, context) do
    send(self(), {:audit_asserted, correlation_id, acted})
    if context[:audit_rows], do: {:ok, ["audit-" <> to_string(acted.record.id)]}, else: :ok
  end

  # The stack a test names in its context, as a deployment's would be.
  @impl true
  def stack(context), do: context[:stack]

  # The gadget the step created: the test's sandbox holds no other test's rows.
  @impl true
  def created(%{resource: Gadget, action: :create, since: since}, _context) do
    case Gadget |> Ash.Query.filter(inserted_at >= ^since) |> Ash.read!(authorize?: false) do
      [gadget] -> gadget
      gadgets -> flunk("expected one gadget created since #{since}, found #{length(gadgets)}")
    end
  end
end

defmodule AshBrowserTests.Fixture.Journeys do
  @moduledoc false
  # Journeys that pass: the generated suite runs every one of them.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :activate_a_widget do
    version(1)
    kind(:how_to)
    title("Activate a widget")
    goal("The widget is active.")
    outcome("The widget is active, and the viewer saw it happen.")
    locales([:en])

    persona(:viewer, :viewer)
    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :viewer_sees_the_widgets, as: :viewer do
      open(:widgets)
      say("The viewer sees the widgets.")
      expect(trace: [:live_mount, {:ash_action, :read}])
      figure(:widgets, mask: [{:as_of, width: "6rem"}])
    end

    step :activate, as: :admin do
      open(:widgets)
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))

      expect(
        trace: [:handle_event, {:ash_action, :activate}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:widget, active: true})

      figure(:activated,
        frame: {:table, "widgets"},
        highlight: {:row, :widget},
        mask: [{:as_of, width: "6rem"}]
      )
    end
  end

  journey :remove_a_widget do
    version(1)
    kind(:how_to)
    title("Remove a widget")
    goal("The widget is gone.")
    outcome("The widget no longer appears.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Gizmo"}])

    step :remove, as: :admin do
      open(:widgets)
      row_action("widgets.remove", on: :widget, confirm: true)
      figure(:confirm, frame: :dialog)
      say("Choose %{action} and confirm.", action: ui({:row_action, "widgets.remove"}))
      expect(trace: [:handle_event, {:ash_action, :remove}])
      figure(:removed, mask: [{:as_of, width: "6rem"}])
    end
  end
end

defmodule AshBrowserTests.Fixture.FormJourneys do
  @moduledoc false
  # Journeys over a stepped form, a search box and a row's primary action that
  # pass: the generated suite runs them beside `Journeys`. A module of their own
  # so the ledger tests' approved runs of `Journeys` stay as they are.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :create_a_gadget_step_by_step do
    version(1)
    kind(:how_to)
    title("Create a gadget step by step")
    goal("A gadget is created through the stepped form.")
    outcome("The gadget exists, of the kind chosen.")
    locales([:en])

    persona(:admin, :admin)

    step :create, as: :admin do
      open(:gadgets)
      fill("form.create", name: "Ratchet")
      next_step("form.create")
      fill("form.create", kind: :toy, note: "Clicks.")
      back("form.create")
      expect(shows: [{:field, "form.create", :name}])
      next_step("form.create")

      say("Name the gadget, then choose its %{kind}.",
        kind: ui({:field, "form.create", :kind})
      )

      figure(:how, frame: {:form, "form.create"})
      submit("form.create", as: :gadget)
      expect(trace: [:handle_event, {:ash_action, :create}], audit: true)
      expect(record: {:gadget, name: "Ratchet", kind: :toy, note: "Clicks."})
    end
  end

  journey :find_and_rename_a_gadget do
    version(1)
    kind(:how_to)
    title("Find a gadget and rename it")
    goal("The gadget found by searching is renamed.")
    outcome("The gadget has its new name.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [sprocket: {:gadget, "Sprocket"}, gizmo: {:gadget, "Gizmo"}])

    step :find, as: :admin do
      open(:gadgets)
      search("gadgets", "Spro")
      say("Search for the gadget.")
      expect(trace: [:handle_event, {:ash_action, :read}])
      figure(:found, frame: {:table, "gadgets"}, highlight: {:row, :sprocket})
    end

    step :rename, as: :admin do
      open_row("gadgets", on: :sprocket)
      fill("form.update", name: "Sprocket II")
      say("Open it, and change its %{name}.", name: ui({:field, "form.update", :name}))
      next_step("form.update")
      submit("form.update")
      expect(trace: [:handle_event, {:ash_action, :update}], audit: true)
      expect(record: {:sprocket, name: "Sprocket II"})
    end
  end
end

defmodule AshBrowserTests.Fixture.MoreJourneys do
  @moduledoc false
  # Journeys the tests run by hand: ones that must fail, one run as a retry, and
  # one the ledger tests approve.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  # The documentation ledger's: it fills the create form, steps through it and
  # back, and never submits it, so the form is not documented by it.
  journey :fills_a_form_and_leaves do
    version(1)
    kind(:how_to)
    title("Fills a form and leaves")
    goal("The create form is filled in and never submitted.")
    outcome("No gadget is created.")
    locales([:en])

    persona(:admin, :admin)

    step :fill, as: :admin do
      open(:gadgets)
      fill("form.create", name: "Ratchet")
      next_step("form.create")
      back("form.create")
      say("Name the gadget, then go back.")
    end
  end

  journey :stops_at_a_failing_step do
    version(1)
    kind(:how_to)
    title("Stops at a failing step")
    goal("Nothing after the failing step runs.")
    outcome("The widget stays inactive.")
    locales([:en])

    persona(:viewer, :viewer)
    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :expects_too_soon, as: :viewer do
      open(:whoami)
      say("The widget is already active, it claims.")
      expect(record: {:widget, active: true})
    end

    step :activate, as: :admin do
      open(:widgets)
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
      expect(trace: [:handle_event, {:ash_action, :activate}])
    end
  end

  journey :loses_a_span do
    version(1)
    kind(:how_to)
    title("Loses a span")
    goal("A span lost in the second step fails the second step.")
    outcome("The third step never runs.")
    locales([:en])

    persona(:admin, :admin)
    persona(:viewer, :viewer)
    world(bind: [first: {:widget, "Sprocket"}, second: {:widget, "Untraced sprocket"}])

    step :activate_the_first, as: :admin do
      open(:widgets)
      row_action("widgets.activate", on: :first)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
      expect(trace: [:handle_event, {:ash_action, :activate}])
    end

    step :activate_the_second, as: :admin do
      row_action("widgets.activate", on: :second)
      say("Choose %{action} again.", action: ui({:row_action, "widgets.activate"}))
      expect(trace: [:handle_event, {:ash_action, :activate}])
    end

    step :viewer_looks, as: :viewer do
      open(:whoami)
      say("The viewer looks.")
    end
  end

  journey :meets_a_console_error do
    version(1)
    kind(:how_to)
    title("Meets a console error")
    goal("A browser failure fails the step it happened in.")
    outcome("The step is failed, and the run is not passed.")
    locales([:en])

    persona(:viewer, :viewer)
    persona(:admin, :admin)

    step :viewer_looks, as: :viewer do
      open(:whoami)
      say("The viewer looks.")
    end

    step :admin_opens_a_broken_page, as: :admin do
      open(:console_error)
      say("The administrator opens a page that logs an error.")
    end
  end

  journey :audits_without_a_row_action do
    version(1)
    kind(:how_to)
    title("Audits without a row action")
    goal("An audit expectation needs an action whose row to find.")
    outcome("The step fails.")
    locales([:en])

    persona(:viewer, :viewer)

    step :viewer_looks, as: :viewer do
      open(:widgets)
      say("The viewer looks.")
      expect(trace: [:live_mount], audit: true)
    end
  end

  journey :passes_on_a_retry do
    version(1)
    kind(:how_to)
    title("Passes on a retry")
    goal("The viewer sees the widgets.")
    outcome("The viewer sees the widgets.")
    locales([:en])

    persona(:viewer, :viewer)

    step :viewer_sees_the_widgets, as: :viewer do
      open(:widgets)
      say("The viewer sees the widgets.")
      expect(trace: [:live_mount, {:ash_action, :read}])
    end
  end

  journey :misses_a_field do
    version(1)
    kind(:how_to)
    title("Misses a field")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_field_note)
      fill("form.create", name: "Ratchet")
      next_step("form.create")
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      fill("form.create", note: "Clicks.")
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :misses_a_next_control do
    version(1)
    kind(:how_to)
    title("Misses a Next control")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_next)
      fill("form.create", name: "Ratchet")
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      next_step("form.create")
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :misses_a_back_control do
    version(1)
    kind(:how_to)
    title("Misses a Back control")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_back)
      fill("form.create", name: "Ratchet")
      next_step("form.create")
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      back("form.create")
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :misses_a_submit_control do
    version(1)
    kind(:how_to)
    title("Misses a submit control")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_submit)
      fill("form.create", name: "Ratchet")
      next_step("form.create")
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      submit("form.create")
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :misses_a_primary_action do
    version(1)
    kind(:how_to)
    title("Misses a primary action")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [sprocket: {:gadget, "Sprocket"}])

    step :start, as: :admin do
      open(:gadgets_without_primary)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      open_row("gadgets", on: :sprocket)
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :misses_a_search_box do
    version(1)
    kind(:how_to)
    title("Misses a search box")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_search)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      search("gadgets", "Spro")
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :misses_an_apply_control do
    version(1)
    kind(:how_to)
    title("Misses an apply control")
    goal("The step that needs the missing control fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_apply)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      search("gadgets", "Spro")
      say("The administrator needs the missing control.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :searches_a_table_that_never_reads do
    version(1)
    kind(:how_to)
    title("Searches a table that never reads")
    goal("A search the table never applies fails its step, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets_without_search_read)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      search("gadgets", "Spro")
      say("The administrator searches, and the table does not change.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :is_refused_a_value do
    version(1)
    kind(:how_to)
    title("Is refused a value")
    goal("A value the server refuses fails the submit, with the field's error.")
    outcome("No gadget is created.")
    locales([:en])

    persona(:admin, :admin)

    step :start, as: :admin do
      open(:gadgets)
      fill("form.create", name: "ratchet")
      next_step("form.create")
      say("The administrator types a name in lower case.")
    end

    step :create_it, as: :admin do
      submit("form.create")
      say("The administrator creates it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end
end

defmodule AshBrowserTests.Fixture.TourJourneys do
  @moduledoc false
  # Journeys whose tour a check must refuse: each activates a widget on a page
  # with one fault (`JourneyWidgetsLive`). The runner's own steps pass on all
  # three, so only the tour check can fail them.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :activate_where_the_anchors_are_swapped do
    version(1)
    kind(:how_to)
    title("Activate a widget")
    goal("The widget is active.")
    outcome("The widget is active.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :activate, as: :admin do
      open(:widgets_swapped)
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
      expect(record: {:widget, active: true})
    end
  end

  journey :activate_where_an_anchor_is_doubled do
    version(1)
    kind(:how_to)
    title("Activate a widget")
    goal("The widget is active.")
    outcome("The widget is active.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :activate, as: :admin do
      open(:widgets_doubled)
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
      expect(record: {:widget, active: true})
    end
  end

  journey :activate_where_no_tour_starts do
    version(1)
    kind(:how_to)
    title("Activate a widget")
    goal("The widget is active.")
    outcome("The widget is active.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :activate, as: :admin do
      open(:widgets_untourable)
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
      expect(record: {:widget, active: true})
    end
  end
end

defmodule AshBrowserTests.Fixture.EvidenceJourneys do
  @moduledoc false
  # Journeys the evidence tests run by hand with `evidence: true`, on the widgets
  # page drawn as an A2UI surface (`JourneyWidgetsLive`, `?evidence=1`).
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :activate_with_evidence do
    version(1)
    kind(:how_to)
    title("Activate a widget")
    goal("The widget is active.")
    outcome("The widget is active, and the viewer saw who they are.")
    locales([:en])

    persona(:admin, :admin)
    persona(:viewer, :viewer)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :activate, as: :admin do
      open(:widgets_evidence)
      figure(:before, mask: [{:as_of, width: "6rem"}])
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
      expect(trace: [:handle_event, {:ash_action, :activate}], audit: true)
      expect(record: {:widget, active: true})
      figure(:activated, frame: {:table, "widgets"}, highlight: {:row, :widget})
    end

    step :viewer_looks, as: :viewer do
      open(:whoami)
      say("The viewer looks.")
    end
  end

  journey :fails_with_evidence do
    version(1)
    kind(:how_to)
    title("Fails with evidence")
    goal("A failed expectation is recorded as failed, and the ones after it as not run.")
    outcome("The second step never runs.")
    locales([:en])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :expects_too_soon, as: :admin do
      open(:widgets_evidence)
      say("The widget is already active, it claims.")
      expect(trace: [:live_mount])
      expect(record: {:widget, active: true})
      expect(trace: [:live_mount])
    end

    step :never_runs, as: :admin do
      row_action("widgets.activate", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.activate"}))
    end
  end

  journey :sees_a_huge_model do
    version(1)
    kind(:how_to)
    title("Sees a huge model")
    goal("A data model over the bound is refused by name, never cut.")
    outcome("The data model is unmeasured.")
    locales([:en])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets_evidence_huge)
      say("The administrator looks.")
    end
  end

  journey :sees_a_surface_twice do
    version(1)
    kind(:how_to)
    title("Sees a surface twice")
    goal("A surface bound twice is not read.")
    outcome("The snapshot is unmeasured.")
    locales([:en])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets_evidence_double)
      say("The administrator looks.")
    end
  end
end
