defmodule AshEnterprise.Journeys.OffboardingAcceptance do
  @moduledoc """
  Offboarding, walked for evidence rather than for a reader: the steps whose runs
  `AshEnterprise.Acceptance.Offboarding`'s criteria are checked against.

  The documented journey (`AshEnterprise.Journeys.Offboarding`) stays documentation
  only. Giving it `:acceptance` would change its declaration, and so the hash its
  approved runs prove, so the same walk is declared again here with the purposes
  `[:acceptance, :regression]`. A journey without `:docs` has no narration, is never
  approved and never published (`AshJourneys.Purpose`), so nothing a reader sees
  depends on it.

  The browser tier walks it with every other configured journey, in English and
  French, and records its evidence (`test/e2e/journeys/journeys_test.exs`): the
  certify workflow compiles the criteria from those runs
  (`mix ash_enterprise.certify.compile`). Neither side names the other: which steps
  evidence which criterion is computed (`mix ash_acceptance.plan`).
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
    goal("The person who is leaving can no longer use the app.")

    outcome(
      "Their account is inactive, and the next thing they do in the app sends them to sign in."
    )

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

    step :deactivate, as: :admin do
      row_action("table.deactivate", on: :leaver, confirm: true)
      figure(:confirm, frame: :dialog)

      expect(
        trace: [:handle_event, {:ash_action, :deactivate}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:leaver, lifecycle_status: :inactive})
    end

    step :signed_out, as: :leaver do
      open(:launcher)
      expect(lands_on: :sign_in)
    end
  end
end
