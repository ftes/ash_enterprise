defmodule AshEnterpriseWeb.A2ui.MissionsUI do
  @moduledoc """
  Missions: agent work with a goal a person approved (ADR 0089). What each is for, where it
  stands, what it waits for from a person and how many of its criteria are met
  (`AshEnterprise.Execution.MissionReading`). What waits comes first, then the newest.

  Read only. A row opens its mission (`AshEnterpriseWeb.A2ui.MissionUI`).

  Served at `/app/missions`, behind the `ont_missions` flag.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Execution.MissionReading
    surface_id "missions"
    title "Missions"
    record_label "mission"

    query :missions do
      search_fields [:goal, :agent]
      sortable [:position]
      default_sort position: :asc
      page_size 20
      max_page_size 100

      preset :waiting do
        filter waiting?: true

        empty_state title: "No mission waits for a person",
                    message: "Choose all missions to see the others."
      end

      empty_state title: "No missions",
                  message: "You may read no mission, or none has been defined."
    end

    component :table do
      fields [:goal, :standing_text, :waits_for, :criteria_count, :agent, :started_at]
      query :missions

      row_layout do
        title :goal
        badge :standing_text
        meta [:waits_for, :criteria_count, :agent, :started_at]
        columns 4
      end

      row_link do
        label "Open"
        href :href
      end
    end

    field :goal do
      label "What it is for"
    end

    field :standing_text do
      label "Where it stands"
    end

    field :waits_for do
      label "Waits for"
      empty_text "Nothing"
    end

    field :criteria_count do
      label "Criteria"
    end

    field :agent do
      label "Agent"
    end

    field :started_at do
      label "Newest run started"
    end
  end
end
