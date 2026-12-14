defmodule AshEnterpriseWeb.A2ui.TeamUI do
  @moduledoc """
  A2UI surface for teams.

  `team_type` is shown but not editable. Changing an owner team to an access
  team strips inherited roles from every member without touching a single role
  row, which is invisible in an audit of role assignments -- so the resource
  makes it immutable and this surface follows.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Accounts.Team
    surface_id "teams"
    title "Teams"
    record_label("team")

    query :default do
      search_fields [:name]
      sortable [:name, :team_type]
      default_sort name: :asc
      page_size 25
    end

    context :team do
      resource AshEnterprise.Accounts.Team
      picker false
    end

    component :table do
      # A narrow column beside its record: the grid stays a grid (ADR 0091,
      # display :compact) — one-line rows, the leading columns that fit.
      display :compact
      fields [:name, :team_type, :description, :is_default]
      read_action :read
      query :default
      select_context :team

      # A CSV of the teams the reader can read, as on screen (ash_a2ui's export).
      # The bulk path is `GET /api/exports/teams`.
      export do
        filename "teams.csv"
        columns [:name, :team_type, :description, :is_default]
        column_select true
      end

      # Without this, rows are flat cell Rows carrying no `weight`, so every
      # column is content-sized: "Sales" and "Enterprise Sales" push everything
      # after them to a different x and nothing lines up down the page. This is
      # the only encoder path that emits weights.
      row_layout do
        title :name
        badge :team_type

        badge_text owner: "Owner",
                   access: "Access",
                   security_group: "Security group",
                   office_group: "Office group"

        meta [:description, :is_default]
        columns 2
      end
    end

    component :detail, :team_detail do
      context :team
      no_record_text "Choose a team to see it here."
      fields [:name, :team_type, :description, :administrator, :members]
    end

    # Record inspector (ADR 0091): the detail sits beside the list as a
    # compact table, not below it. Selecting a row puts the record in the
    # address; at phone width the selection activates the record tab, and
    # the list tab returns.
    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:team]

      column :record,
        weight: 2,
        min: 320,
        expanded: true,
        components: [:team_detail],
        label: "Record"
    end

    field :administrator do
      label "Administrator"
      link :administrator
      link_label :email
    end

    field :members do
      label "Members"
      links :users
      link_label :email
    end

    component :form do
      fields [:name, :description, :team_type]
      create_action :create

      # Teams are one of the few surfaces with a real create *and* update
      # story: the resource's primary `update` accepts name/description (the
      # form's `team_type` input is create-only and is dropped server-side,
      # exactly as the resource's `accept` dictates). This is what turns the
      # experience layer's Edit control and "Save changes" action bar on for
      # this surface.
      update_action :update
    end
  end
end
