defmodule AshEnterprise.Acceptance.Offboarding do
  @moduledoc """
  ash_enterprise's own acceptance criteria for offboarding (`ash_acceptance`), written
  in the vocabulary its journeys are written in: the same surfaces, personas, world and
  gettext backend (`AshEnterprise.Journeys.*`), so a rename fails both sides.

  No criterion names a journey. Which journey steps can evidence each one is computed
  (`mix ash_acceptance.plan --check`, in `check` and CI); today that is
  `AshEnterprise.Journeys.OffboardingAcceptance`, the one journey whose purposes include
  `:acceptance`. The criteria are compiled against that journey's recorded runs by the
  certify workflow (`.github/workflows/certify-homelab.yml`,
  `mix ash_enterprise.certify.compile`), and a candidate is certified by two people who
  hold the QA role (`AshEnterprise.Quality.Certification`).

  Changing a criterion's wording or what it observes needs its `version` bumped and
  `mix ash_acceptance.lock` run; `mix ash_acceptance.export --sdlc` writes
  `.sdlc/acceptance/OFF-1.yaml` from it.
  """

  use AshAcceptance.Spec,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World,
    gettext: AshEnterpriseWeb.Gettext

  item "OFF-1" do
    title "A leaver loses access"
    locales [:en, :fr]
    source "controls:CC6.2,CC6.3"
  end

  criterion :deactivating_marks_them_inactive do
    id "OFF-1/AC-1"
    risk(:high)

    wording(
      given: "a person who is leaving is listed among the users",
      when: "an administrator deactivates them from their row and confirms",
      then: "their row shows them inactive, and their account is inactive"
    )

    as :tenant_admin
    given(fixtures: [{:tenant_admin, "admin"}, {:member, "dana"}])
    act(row_action: {:users, "table.deactivate"})

    observe do
      rows(table: "table", of: "dana", count: 1)

      cell(
        table: "table",
        row: "dana",
        column: :lifecycle_status,
        equals: t("Inactive", domain: "a2ui_metadata")
      )

      record("dana", lifecycle_status: :inactive)
    end
  end

  criterion :their_next_action_signs_them_out do
    id "OFF-1/AC-2"
    risk(:high)

    wording(
      given: "a person has been deactivated while signed in",
      when: "they next open the app",
      then: "they land on sign in"
    )

    as :member
    given(fixture: {:member, "dana"})
    act(open: :launcher)

    observe do
      lands_on :sign_in
    end
  end

  criterion :the_users_list_is_in_french do
    id "OFF-1/AC-3"
    risk(:medium)

    wording(
      given: "an administrator's language is French",
      when: "they open the users list",
      then: "every label on it is in French"
    )

    as :tenant_admin
    act(open: :users)
    locale(:fr)

    observe do
      untranslated(:none)
      text includes: [t("Users", domain: "a2ui_metadata")]

      judged(:no_english_visible,
        from: [:figure, :a11y_text],
        question: "Is any label, heading, button or status on this screen not in French?"
      )
    end
  end
end
