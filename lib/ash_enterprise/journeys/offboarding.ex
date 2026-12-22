defmodule AshEnterprise.Journeys.Offboarding do
  @moduledoc """
  Offboarding, as the person who does it walks it: an administrator deactivates
  someone who is leaving, from the users surface.

  The browser tier walks it in English and French
  (`test/e2e/journeys/journeys_test.exs`), and only an approved passing run of it
  is published (`priv/journeys/`, `mix ash_journeys.approve`). What it says is
  what that run proved:

    * deactivating asks for confirmation first, and the journey shows the dialog;
    * the action is traced from the server's event to the `deactivate` action
      under one correlation id, and that correlation id wrote the audit row;
    * the person's account is inactive afterwards;
    * deactivating them starts the offboarding process, which waits for an
      administrator to review what they held (version 2). The world makes the
      `offboarding` pack live as a tenant does;
    * the next time they open the app, they land on sign in. Nobody is
      disconnected at once: the next thing they do sends them there.

  `metadata` names the controls it is evidence for; only the evidence sink reads it.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World,
    processes: AshEnterprise.Journeys.Processes

  journey :revoke_a_leavers_access do
    version(2)
    # Documentation only, the default: left out of the IR, so the approved hash holds.
    purpose [:docs]
    kind :how_to
    title "Revoke a leaver's access"
    goal("The person who is leaving can no longer use the app.")

    outcome(
      "Their account is inactive, and the next thing they do in the app sends them to sign in."
    )

    locales([:en, :fr])
    metadata controls: ["CC6.2", "CC6.3"]

    persona(:admin, :tenant_admin)
    persona(:leaver, :member)

    world(
      packs: [:offboarding],
      bind: [admin: {:tenant_admin, "admin"}, leaver: {:member, "dana"}],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [admin: [created_on: {0, :minute}], leaver: [created_on: {30, :minute}]]
    )

    step :leaver_is_signed_in, as: :leaver do
      open(:launcher)
      expect(lands_on: :launcher)
      say("The person who is leaving is still signed in, with the app open.")
    end

    step :find_the_person, as: :admin do
      open(:users)
      say("Open %{surface} and find the person who is leaving.", surface: ui(:users))

      figure(:people,
        frame: :page,
        highlight: {:row, :leaver},
        mask: [{:as_of, width: "6rem"}]
      )
    end

    step :deactivate, as: :admin do
      row_action("table.deactivate", on: :leaver, confirm: true)

      say("Choose %{action} on their row, and confirm.",
        action: ui({:row_action, "table.deactivate"})
      )

      figure(:confirm, frame: :dialog)

      note(:warning, "The next thing they do in the app sends them to sign in.")

      note(:info, "An administrator then reviews what they held.")

      expect(
        trace: [:handle_event, {:ash_action, :deactivate}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:leaver, lifecycle_status: :inactive})
      expect(task: {"accounts.offboard_leaver", "Review", :waiting}, subject: :leaver)
      figure(:deactivated, frame: {:row, :leaver})
    end

    step :their_next_action_signs_them_out, as: :leaver do
      open(:launcher)
      expect(lands_on: :sign_in)
      say("The next time they open the app, they are sent to sign in.")
      figure(:sign_in, frame: :page)
    end
  end
end
