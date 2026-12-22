defmodule AshBrowserTests.Fixture.PendingJourneys do
  @moduledoc false
  # A journey the fixture application cannot run yet: it names a row action and a
  # surface that do not exist. It is pending, so the generated suite skips it.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :archive_a_widget do
    version(1)
    kind(:how_to)
    pending("needs archiving in the fixture application")
    title("Archive a widget")
    goal("The widget is archived.")
    outcome("The widget is in the archive.")
    locales([:en, :fr])

    persona(:admin, :admin)
    world(bind: [widget: {:widget, "Sprocket"}])

    step :archive, as: :admin do
      open(:widgets)
      row_action("widgets.archive", on: :widget)
      say("Choose %{action}.", action: ui({:row_action, "widgets.archive"}))
    end

    step :find_it, as: :admin do
      open(:widget_archive)
      say("Open the archive.")
    end
  end
end
