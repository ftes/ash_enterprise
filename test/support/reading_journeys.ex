defmodule AshEnterprise.Test.ReadingJourneys do
  @moduledoc """
  Journeys whose main persona acts on no surface, for the guide audience tests only
  (`AshEnterprise.Journeys.AudienceTest`). Neither is configured, walked or approved;
  a test names this module in `config :ash_journeys, journeys:` for as long as it runs.

    * `look_over_the_audit_trail`: the main persona only opens the audit trail, whose
      door needs an audit grant.
    * `watch_someone_sign_in`: the main persona takes no step at all; only the second
      persona opens the launcher.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :look_over_the_audit_trail do
    version(1)
    kind :how_to
    title "Look over the audit trail"
    goal("You have seen the latest changes.")
    outcome("The audit trail is open.")
    locales([:en])

    persona(:admin, :tenant_admin)

    world(
      bind: [admin: {:tenant_admin, "admin"}],
      clock: ~U[2026-03-02 09:00:00Z]
    )

    step :open_the_trail, as: :admin do
      open(:audit)
      say("Open the audit trail.")
    end
  end

  journey :watch_someone_sign_in do
    version(1)
    kind :how_to
    title "Watch someone sign in"
    goal("Someone is signed in.")
    outcome("The launcher is open.")
    locales([:en])

    persona(:admin, :tenant_admin)
    persona(:member, :member)

    world(
      bind: [admin: {:tenant_admin, "admin"}, member: {:member, "dana"}],
      clock: ~U[2026-03-02 09:00:00Z]
    )

    step :member_is_signed_in, as: :member do
      open(:launcher)
      say("Someone is signed in.")
    end
  end
end
