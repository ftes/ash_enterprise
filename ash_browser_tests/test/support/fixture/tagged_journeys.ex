defmodule AshBrowserTests.Fixture.TaggedJourneys do
  @moduledoc false
  # Journeys whose declarations the tag tests read (`journey_tags_test.exs`): their
  # purposes, locales and metadata become the generated tests' tags. Never run.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :proves_two do
    version(1)
    purpose([:acceptance, :regression])
    title("Proves two")
    goal("It proves two criteria.")
    outcome("Both are proven.")
    locales([:en, :fr])

    metadata(
      proves: ["AC2", "AC3"],
      walks: :widgets,
      scenarios: [],
      owner: [team: "people"]
    )

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_one do
    version(1)
    kind(:how_to)
    title("Proves one")
    goal("It proves one criterion.")
    outcome("It is proven.")
    locales([:en])
    metadata(proves: "AC2", count: 7)

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
      say("The administrator looks.")
    end
  end

  journey :proves_nothing do
    version(1)
    purpose(:regression)
    title("Proves nothing")
    goal("It names no criterion.")
    outcome("Nothing is proven.")
    locales([:en])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end
end

defmodule AshBrowserTests.Fixture.BadlyTaggedJourneys do
  @moduledoc false
  # One journey per metadata value a tagged key cannot hold (`journey_tags_test.exs`).
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :proves_objects do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: [[criterion: "AC2"], [criterion: "AC3"]])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_an_object do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: [criterion: "AC2"])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_a_map do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: %{criterion: "AC2"})

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_nested_lists do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: [["AC2", "AC3"]])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_nil do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: nil)

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_a_float do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: 2.5)

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_an_empty_id do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: [""])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end

  journey :proves_a_colon do
    version(1)
    purpose(:regression)
    title("Badly tagged")
    goal("Its metadata cannot be a tag.")
    outcome("Tagging it fails.")
    locales([:en])
    metadata(proves: ["CRIT:AC2"])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widgets)
    end
  end
end

defmodule AshBrowserTests.Fixture.PendingTaggedJourneys do
  @moduledoc false
  # A pending journey with tagged metadata (`journey_tags_test.exs`): its tests are
  # skipped and still carry the declaration's tags.
  use AshJourneys.Journeys,
    surfaces: AshBrowserTests.Fixture.JourneySurfaces,
    personas: AshBrowserTests.Fixture.JourneyPersonas,
    world: AshBrowserTests.Fixture.JourneyWorld

  journey :proves_later do
    version(1)
    purpose(:acceptance)
    pending("waits for a criterion the fixture does not meet yet")
    title("Proves later")
    goal("It will prove a criterion.")
    outcome("It is proven, later.")
    locales([:en])
    metadata(proves: ["AC4"])

    persona(:admin, :admin)

    step :look, as: :admin do
      open(:widget_criteria)
    end
  end
end
