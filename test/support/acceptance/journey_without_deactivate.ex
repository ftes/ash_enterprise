defmodule AshEnterprise.Test.Acceptance.JourneyWithoutDeactivate do
  @moduledoc """
  `AshEnterprise.Journeys.OffboardingAcceptance`'s journey with its `deactivate` step
  deleted, and nothing else changed, for the plan check's test
  (`AshEnterprise.Acceptance.PlanTest`): configured in its place, no step deactivates
  anyone, so the criterion that needs one is unreachable and `plan --check` fails.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :a_leaver_loses_access do
    version(1)
    purpose [:acceptance, :regression]
    title "A leaver loses access"
    goal("A person who is leaving can no longer use the app.")
    outcome("Their account is inactive, and the next thing they do sends them to sign in.")
    locales([:en, :fr])

    persona(:admin, :tenant_admin)
    persona(:leaver, :member)

    world(
      bind: [admin: {:tenant_admin, "admin"}, leaver: {:member, "dana"}],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [admin: [created_on: {0, :minute}], leaver: [created_on: {30, :minute}]]
    )

    step :leaver_is_signed_in, as: :leaver do
      open(:launcher)
      expect(lands_on: :launcher)
    end

    step :open_the_users, as: :admin do
      open(:users)
      figure(:users, frame: :page, mask: [{:as_of, width: "6rem"}])
    end

    step :signed_out, as: :leaver do
      open(:launcher)
      expect(lands_on: :sign_in)
    end
  end
end
