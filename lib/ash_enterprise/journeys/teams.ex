defmodule AshEnterprise.Journeys.Teams do
  @moduledoc """
  Teams, as an administrator sets one up: create it from the teams surface, then
  open its row and rename it.

  The browser tier walks it in English and French
  (`test/e2e/journeys/journeys_test.exs`), and only an approved passing run of it
  is published (`priv/journeys/`, `mix ash_journeys.approve`). What it says is
  what that run proved:

    * the create form is filled and submitted, and the new team is listed;
    * the team's row opens its edit form, and saving the new name renames it;
    * each save is traced from the server's event to its action (`create`, then
      `update`) under one correlation id, and that correlation id wrote the audit
      row for the team.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :create_and_rename_a_team do
    version(1)
    # Documentation only, the default: left out of the IR, so the approved hash holds.
    purpose [:docs]
    kind :how_to
    title "Create a team and rename it"
    goal("A new team is set up, under the name it should have.")
    outcome("The team is listed under its new name.")
    locales([:en, :fr])

    persona(:admin, :tenant_admin)

    world(
      bind: [admin: {:tenant_admin, "admin"}],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [admin: [created_on: {0, :minute}]]
    )

    step :create_the_team, as: :admin do
      open(:teams)

      fill("form.create",
        name: "Platform",
        description: "Runs the shared services.",
        team_type: :owner
      )

      say(
        "Open %{surface}, start a new team, and give it a %{name}, a %{description} and a %{type}.",
        surface: ui(:teams),
        name: ui({:field, "form.create", :name}),
        description: ui({:field, "form.create", :description}),
        type: ui({:field, "form.create", :team_type})
      )

      figure(:filled, frame: {:form, "form.create"})
      submit("form.create", as: :team)

      expect(
        trace: [:handle_event, {:ash_action, :create}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:team, name: "Platform"})

      figure(:created,
        frame: {:table, "table"},
        highlight: {:row, :team},
        mask: [{:yes_no, width: "3rem"}]
      )
    end

    step :rename_the_team, as: :admin do
      open_row("table", on: :team)
      fill("form.update", name: "Platform services")

      say("Open the team's row, change its %{name}, and save.",
        name: ui({:field, "form.update", :name})
      )

      figure(:renamed_form, frame: {:form, "form.update"})
      submit("form.update")

      expect(
        trace: [:handle_event, {:ash_action, :update}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:team, name: "Platform services"})

      figure(:renamed,
        frame: {:table, "table"},
        highlight: {:row, :team},
        mask: [{:yes_no, width: "3rem"}]
      )
    end
  end
end
