defmodule AshEnterprise.Test.RegressionJourneys do
  @moduledoc """
  A journey that is not documentation, for the ledger and planning tests only
  (`AshEnterprise.JourneyLedgerTest`). It is not configured, so the Journeys job
  does not walk it and the lock does not list it; a test passes this module beside
  the configured ones.

    * `look_over_the_roles`: `purpose [:regression]`. Its one step opens the roles
      surface, which no documentation journey walks (it carries an `:undocumented`
      waiver in `AshEnterpriseWeb.E2E.Surfaces`). It needs no kind and no narration,
      and it is never approved, so it never documents that surface.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :look_over_the_roles do
    version(1)
    purpose([:regression])
    title "Look over the roles"
    goal("You have seen the roles.")
    outcome("The roles are listed.")
    locales([:en, :fr])

    persona(:admin, :tenant_admin)

    world(
      bind: [admin: {:tenant_admin, "admin"}],
      clock: ~U[2026-03-02 09:00:00Z]
    )

    step :open_the_roles, as: :admin do
      open(:roles)
    end
  end
end
