defmodule AshEnterpriseWeb.E2E.SearchJourney do
  @moduledoc """
  A test-only journey that searches the teams table, on the admin catalog the
  application renders, for a name no team has. The browser tier walks it in
  `test/e2e/journey_search_test.exs`; it is not configured, so nothing approves
  or publishes it, and its run is never in the Journeys job's.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :search_the_teams do
    version(1)
    kind :how_to
    title "Search the teams"
    goal("Only the teams whose name matches are listed.")
    outcome("The table lists the teams that match.")
    locales([:en])

    persona(:admin, :tenant_admin)

    world(
      bind: [admin: {:tenant_admin, "admin"}],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [admin: [created_on: {0, :minute}]]
    )

    step :search, as: :admin do
      open(:teams)
      search("table", "zz-no-such-team")
      say("Open %{surface} and search it by name.", surface: ui(:teams))
      expect(trace: [:handle_event, {:ash_action, :read}])
    end
  end
end
