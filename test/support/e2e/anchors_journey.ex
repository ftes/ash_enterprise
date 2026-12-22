defmodule AshEnterpriseWeb.E2E.AnchorsJourney do
  @moduledoc """
  A test-only journey that walks the users table through its manifest anchors
  on the admin catalog the application renders: it sorts the people by email,
  turns to the next page, leaves for the teams, and goes back in the browser's
  history to the people as it left them. The browser tier walks it in English and
  French in `test/e2e/journey_anchors_test.exs`; it is not configured, so nothing
  approves or publishes it.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :browse_the_people do
    version(1)
    kind :how_to
    title "Browse the people"
    goal("The people come back sorted and paged as they were left.")
    outcome("The people are where the admin left them.")
    locales([:en, :fr])

    persona(:admin, :tenant_admin)

    # Twenty-six people: the users table runs to a second page.
    world(
      bind: [
        admin: {:tenant_admin, "admin"},
        m1: {:member, "member1"},
        m2: {:member, "member2"},
        m3: {:member, "member3"},
        m4: {:member, "member4"},
        m5: {:member, "member5"},
        m6: {:member, "member6"},
        m7: {:member, "member7"},
        m8: {:member, "member8"},
        m9: {:member, "member9"},
        m10: {:member, "member10"},
        m11: {:member, "member11"},
        m12: {:member, "member12"},
        m13: {:member, "member13"},
        m14: {:member, "member14"},
        m15: {:member, "member15"},
        m16: {:member, "member16"},
        m17: {:member, "member17"},
        m18: {:member, "member18"},
        m19: {:member, "member19"},
        m20: {:member, "member20"},
        m21: {:member, "member21"},
        m22: {:member, "member22"},
        m23: {:member, "member23"},
        m24: {:member, "member24"},
        m25: {:member, "member25"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [admin: [created_on: {0, :minute}]]
    )

    step :browse, as: :admin do
      open(:users)
      sort("table.sort.email", :desc)
      page("table.page", :next)
      say("Open %{surface}, sort them by email and turn the page.", surface: ui(:users))
    end

    step :return, as: :admin do
      open(:teams)
      back(to: :users, anchor: "table.history")
      say("Look at the teams, then go back to the people.")
    end
  end
end
