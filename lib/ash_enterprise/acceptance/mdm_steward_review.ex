defmodule AshEnterprise.Acceptance.MdmStewardReview do
  @moduledoc """
  The steward queue's acceptance criteria (item `MDM-1`, ADR 0091): with a
  long queue, several exceptions and a narrow viewport, the steward can tell
  what needs attention, why, and what they can do next without losing their
  place. What the vocabulary observes here is the record-level outcome of
  each verdict and the on-screen labels of the three columns; what it cannot
  observe (the address keeping the selection across a reload, the tab strip
  and focus at 390px, three panes side by side at desk width, axe, the
  audit row's correlation id) is proven by the browser tier and the
  Playwright spec instead, and is named in ADR 0091 as such.

  The criteria are `deterministic true`: each claim is one of their
  observations. Changing a criterion's wording or what it observes needs its
  `version` bumped and `mix ash_acceptance.lock` run;
  `mix ash_acceptance.export --sdlc` writes `.sdlc/acceptance/MDM-1.yaml`
  from it.
  """

  use AshAcceptance.Spec,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World,
    gettext: AshEnterpriseWeb.Gettext

  item "MDM-1" do
    title "Decide a match candidate"
    locales [:en, :fr]
  end

  criterion :the_pair_and_the_evidence_are_on_one_screen do
    id "MDM-1/AC-1"
    risk(:high)

    wording(
      given: "candidates are waiting for a verdict",
      when: "a steward opens one in the queue",
      then: "the queue, the pair and the evidence are on one screen"
    )

    as :tenant_admin
    given(fixtures: [{:tenant_admin, "steward"}, {:match_candidate, "Cand 1"}])
    act(open_row: {:steward, "table"})

    observe do
      rows(table: "table", of: "Cand 1", count: 1)

      text includes_all: [
             t("The pair", domain: "a2ui_metadata"),
             t("Evidence", domain: "a2ui_metadata")
           ]
    end
  end

  criterion :rejecting_keeps_the_staged_record_its_own do
    id "MDM-1/AC-2"
    risk(:high)

    wording(
      given: "a candidate that is not the same person",
      when: "the steward rejects the match",
      then: "the candidate is rejected and the queue no longer lists it"
    )

    as :tenant_admin
    given(fixtures: [{:tenant_admin, "steward"}, {:match_candidate, "Cand 1"}])
    act(row_action: {:steward, "table.reject"})

    observe do
      record("Cand 1", status: :rejected)
      rows(table: "table", of: "Cand 1", count: 0)
    end
  end

  criterion :confirming_merges_into_the_golden do
    id "MDM-1/AC-3"
    risk(:high)

    wording(
      given: "a candidate that is the same person",
      when: "the steward confirms the match",
      then: "the staged record is merged into the golden one"
    )

    as :tenant_admin
    given(fixtures: [{:tenant_admin, "steward"}, {:match_candidate, "Cand 2"}])
    act(row_action: {:steward, "table.confirm"})

    observe do
      record("Cand 2", status: :confirmed)
    end
  end

  criterion :unsure_records_the_verdict_and_stays_open do
    id "MDM-1/AC-4"
    risk(:high)

    wording(
      given: "a candidate the steward cannot decide",
      when: "they mark it unsure",
      then: "their verdict is recorded and the candidate stays open"
    )

    as :tenant_admin
    given(fixtures: [{:tenant_admin, "steward"}, {:match_candidate, "Cand 3"}])
    act(row_action: {:steward, "table.escalate"})

    observe do
      record("Cand 3", status: :pending)
    end
  end

  criterion :every_label_is_in_the_stewards_language do
    id "MDM-1/AC-5"
    risk(:medium)

    wording(
      given: "a steward whose language is French",
      when: "they open the queue",
      then: "every label on it is in French"
    )

    as :tenant_admin
    given(fixtures: [{:tenant_admin, "steward"}])
    locale(:fr)
    act(open: :steward)

    observe do
      untranslated(:none)

      text includes_all: [
             t("The pair", domain: "a2ui_metadata"),
             t("Evidence", domain: "a2ui_metadata")
           ]
    end
  end
end
