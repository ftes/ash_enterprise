defmodule AshEnterpriseWeb.A2ui.MissionUI do
  @moduledoc """
  One mission (ADR 0089): where it stands and what it waits for, its acceptance criteria one
  by one, each with its verdict as a mark and the reason where there is none, and what
  happened in its newest run.

  A criterion is marked met or not met only where a current verdict says so and the reader may
  see what it rests on. Anything else is unknown, out of date or proposed, with why
  (`AshEnterprise.Execution.Missions.Reading`).

  Read only. The mission is the one its address names, so it has no picker. Served at
  `/app/missions/:id` (`AshEnterpriseWeb.MissionsLive`), behind the `ont_missions` flag.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Execution.MissionReading
    surface_id "mission"
    title "Mission"
    component_order :declared

    context :mission do
      resource AshEnterprise.Execution.MissionReading
      option_label :goal
      picker false
    end

    query :criteria do
      sortable [:position]
      default_sort position: :asc
      page_size 50
      max_page_size 200
      empty_state title: "This mission has no criteria", message: "A run cannot be judged on it."
    end

    query :events do
      sortable [:position]
      default_sort position: :asc
      page_size 25
      max_page_size 200
    end

    page_header do
      context :mission
      title :goal
      crumb "Missions", href: "/app/missions", live: :navigate
      tag :standing_text
      meta :criteria_count

      header_action :follow_run do
        label "Follow the run"
        href :run_href
      end
    end

    component :detail, :what_is_hidden do
      context :mission
      lead true
      visible :hidden?

      alert do
        variant :warning
        title "Part of this mission is hidden from you"
        message :hidden
      end
    end

    component :detail, :facts do
      context :mission
      fields [:waits_for, :agent, :approved, :limits, :started_at]
      hide_empty [:started_at]
      no_record_text "Choose a mission from the list to see it here."
    end

    component :table, :criteria do
      resource AshEnterprise.Execution.MissionCriterion
      heading "Criteria"
      description "What must hold for the mission to be done, as its newest run was judged."
      fields [:wording, :why, :check, :recorded]
      query :criteria
      context_filter mission_id: :mission
      require_context [:mission]

      row_layout do
        title :wording
        meta [:why, :check]
        expand [:recorded]
        expand_label "What the check recorded"
        columns 2
      end
    end

    component :table, :events do
      resource AshEnterprise.Execution.MissionEvent
      label "What happened"
      description "The newest run, oldest first, as far as you may read it."
      hide_when_empty true
      display :timeline
      date_field :at
      fields [:what, :status, :recorded]
      query :events
      context_filter mission_id: :mission
      require_context [:mission]

      row_layout do
        title :what
        badge :status

        badge_text waiting: "Waiting",
                   running: "Running",
                   succeeded: "Succeeded",
                   failed: "Failed",
                   cancelled: "Cancelled",
                   uncertain: "Not known"

        badge_tones uncertain: :warning
        meta [:recorded]
      end
    end

    field :waits_for do
      label "Waits for"
      empty_text "Nothing"
    end

    field :agent do
      label "Agent"
    end

    field :approved do
      label "Approved"
      empty_text "Not approved"
    end

    field :limits do
      label "Limits of a run"
      empty_text "None set"
    end

    field :started_at do
      label "Newest run started"
    end

    field :wording do
      label "Criterion"
      mark {:calc, :mark}
      sign {:calc, :met?}
      mark_words admitted: [yes: "Met", no: "Not met"], proposed: "Needs a person"
    end

    field :why do
      label "Why"
    end

    field :check do
      label "How it is checked"
    end

    field :recorded do
      label "As recorded"
    end

    field :what do
      label "What happened"
    end

    field :status do
      label "Status"
    end
  end
end
