defmodule AshBrowserTests.Fixture.AnchorJourneys do
  @moduledoc false
  # Journeys that act through the gizmos' manifest anchors
  # (`JourneyGizmosLive`): one that uses every kind, and ones that must fail at
  # their second step, `needs_it`, each for one reason.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :browse_the_gizmos do
    version(1)
    kind(:how_to)
    title("Browse the gizmos")
    goal("The gizmos are narrowed, sorted and paged, one is opened, and the list comes back.")
    outcome("The list is as it was left.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [
        alpha: {:gizmo, "Alpha"},
        bravo: {:gizmo, "Bravo"},
        charlie: {:gizmo, "Charlie"}
      ]
    )

    step :narrow, as: :admin do
      open(:gizmos)
      tab("gizmos.tab.archived")
      tab("gizmos.tab.current")
      select_card("gizmos.card.open")
      sort("gizmos.sort.name", :desc)
      page("gizmos.page", :next)
      say("Narrow the gizmos to the open ones, sort them and turn the page.")
    end

    step :look, as: :admin do
      reveal("gizmos.reveal.site", on: :alpha)
      primary_action("gizmos.primary_action", on: :alpha)
      back(to: :gizmos, anchor: "gizmos.history")
      say("See every site of a gizmo, open it, and go back to the list.")
    end
  end

  # A page step turns either way, each through its own control.
  journey :pages_there_and_back do
    version(1)
    kind(:how_to)
    title("Pages there and back")
    goal("The gizmos are paged forward, then back.")
    outcome("The list is on its first page again.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :forward, as: :admin do
      open(:gizmos)
      page("gizmos.page", :next)
      say("The administrator turns to the next page.")
    end

    step :back, as: :admin do
      page("gizmos.page", :previous)
      say("The administrator turns back.")
    end
  end

  # Journeys that fail at their second step, `needs_it`, each for one reason;
  # the third never runs.

  @doc false
  def failing,
    do:
      ~w(lacks_a_tab hides_a_sort disables_a_card sorts_to_no_effect reveals_nothing opens_nothing pages_past_the_last goes_back_to_no_list comes_back_to_a_fresh_list reads_two_surfaces)a

  journey :lacks_a_tab do
    version(1)
    kind(:how_to)
    title("Lacks a tab")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_no_tab)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      tab("gizmos.tab.archived")
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :hides_a_sort do
    version(1)
    kind(:how_to)
    title("Hides a sort")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_hidden_sort)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      sort("gizmos.sort.name", :desc)
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :disables_a_card do
    version(1)
    kind(:how_to)
    title("Disables a card")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_disabled_card)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      select_card("gizmos.card.open")
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :sorts_to_no_effect do
    version(1)
    kind(:how_to)
    title("Sorts to no effect")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_inert_sort)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      sort("gizmos.sort.name", :desc)
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :reveals_nothing do
    version(1)
    kind(:how_to)
    title("Reveals nothing")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_inert_reveal)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      reveal("gizmos.reveal.site", on: :alpha)
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :opens_nothing do
    version(1)
    kind(:how_to)
    title("Opens nothing")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_inert_primary)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      primary_action("gizmos.primary_action", on: :alpha)
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :pages_past_the_last do
    version(1)
    kind(:how_to)
    title("Pages past the last")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos)
      page("gizmos.page", :next)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      page("gizmos.page", :next)
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :goes_back_to_no_list do
    version(1)
    kind(:how_to)
    title("Goes back to no list")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      open(:widgets)
      back(to: :gizmos, anchor: "gizmos.history")
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  journey :comes_back_to_a_fresh_list do
    version(1)
    kind(:how_to)
    title("Comes back to a fresh list")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_forgetful)
      sort("gizmos.sort.name", :desc)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      primary_action("gizmos.primary_action", on: :charlie)
      back(to: :gizmos_forgetful, anchor: "gizmos.history")
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end

  # The persona presses Back on a page that is still reading: the list it goes back to
  # reads the same rows as before, so the gizmo can still be opened from it.
  journey :goes_back_from_a_page_still_reading do
    version(1)
    kind(:how_to)
    title("Goes back from a page still reading")
    goal("The list is as it was left.")
    outcome("A gizmo is opened from the list.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos)
      sort("gizmos.sort.name", :desc)
      say("Sort the gizmos.")
    end

    step :return, as: :admin do
      open(:gizmos_slow_read)
      back(to: :gizmos, anchor: "gizmos.history")
      primary_action("gizmos.primary_action", on: :charlie)
      say("Go back to the list and open a gizmo.")
    end
  end

  journey :reads_two_surfaces do
    version(1)
    kind(:how_to)
    title("Reads two surfaces")
    goal("The step that needs it fails, and no later one.")
    outcome("The step after it never runs.")
    locales([:en])

    persona(:admin, :admin)

    world(
      bind: [alpha: {:gizmo, "Alpha"}, bravo: {:gizmo, "Bravo"}, charlie: {:gizmo, "Charlie"}]
    )

    step :start, as: :admin do
      open(:gizmos_double_surface)
      say("The administrator starts.")
    end

    step :needs_it, as: :admin do
      sort("gizmos.sort.name", :desc)
      say("The administrator needs it.")
    end

    step :after, as: :admin do
      say("Nothing here runs.")
    end
  end
end
