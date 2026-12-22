defmodule AshEnterprise.Journeys.StewardReview do
  @moduledoc """
  The steward queue, as the person deciding a match works it: open the
  queue, read the pair and the evidence beside it, and give each candidate a
  verdict — reject, confirm, or mark it unsure.

  The browser tier walks it in English and French
  (`test/e2e/journeys/journeys_test.exs`), and only an approved passing run of
  it is published (`priv/journeys/`, `mix ash_journeys.approve`). What it says
  is what that run proved:

    * the queue, the pair and the evidence are on one screen (the
      `layout` of ADR 0091);
    * each verdict is traced from the server's event to its person-gated
      action under one correlation id, and that correlation id wrote the
      audit row for the candidate;
    * reject leaves the candidate rejected, confirm merges the staged record
      into the golden one, and unsure records the verdict and keeps the
      candidate open.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :decide_a_match_candidate do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Decide a match candidate"
    goal("Each candidate in the steward queue gets a person's verdict.")
    outcome("Each candidate has a verdict: rejected, confirmed, or marked unsure.")
    locales([:en, :fr])

    persona(:steward, :tenant_admin)

    world(
      bind: [
        steward: {:tenant_admin, "steward"},
        to_reject: {:match_candidate, "Cand 1"},
        to_confirm: {:match_candidate, "Cand 2"},
        to_escalate: {:match_candidate, "Cand 3"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [steward: [created_on: {0, :minute}]]
    )

    step :open_the_queue, as: :steward do
      open(:steward)
      figure(:queue, frame: :page)

      say(
        "Open %{surface}. The queue lists every candidate waiting for a verdict; choose one to read the pair beside it.",
        surface: ui(:steward)
      )
    end

    step :read_the_pair_and_the_evidence, as: :steward do
      open_row("table", on: :to_reject)
      figure(:pair_and_evidence, frame: :page)

      say(
        "The staged record and the possible duplicate sit side by side, with the reason they matched on the right."
      )
    end

    step :reject_the_match, as: :steward do
      row_action("table.reject", on: :to_reject)

      expect(
        trace: [:handle_event, {:ash_action, :reject}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:to_reject, status: :rejected})
      figure(:rejected, frame: {:table, "table"})

      say(
        "When they are different people, %{action} keeps the staged record as a record of its own.",
        action: ui({:row_action, "table.reject"})
      )
    end

    step :confirm_the_match, as: :steward do
      open_row("table", on: :to_confirm)
      row_action("table.confirm", on: :to_confirm)

      expect(
        trace: [:handle_event, {:ash_action, :confirm}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:to_confirm, status: :confirmed})

      say(
        "When they are the same person, %{action} merges the staged record into the golden one.",
        action: ui({:row_action, "table.confirm"})
      )
    end

    step :mark_it_unsure, as: :steward do
      open_row("table", on: :to_escalate)
      row_action("table.escalate", on: :to_escalate)

      expect(
        trace: [:handle_event, {:ash_action, :escalate}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:to_escalate, status: :pending})

      say(
        "Not sure? %{action} records your verdict and keeps the candidate open for a senior steward.",
        action: ui({:row_action, "table.escalate"})
      )
    end
  end
end
