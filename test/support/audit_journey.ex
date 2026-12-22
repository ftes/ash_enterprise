defmodule AshEnterprise.Test.AuditJourney do
  @moduledoc """
  A journey for the guide audience tests only (`AshEnterprise.Journeys.JourneyGuideTest`):
  its main persona acts on the audit trail, whose door needs an audit grant, while a
  second persona only opens the launcher. It is never configured, walked or approved;
  a test names it in `config :ash_journeys, journeys:` for as long as it runs.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :read_an_audit_entry do
    version(1)
    kind :how_to
    title "Read an audit entry"
    goal("You know who made a change, and when.")
    outcome("You have read the entry.")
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

    step :open_an_entry, as: :admin do
      open(:audit)
      open_row("table", on: :admin)
      say("Open an entry of the audit trail.")
    end
  end
end
