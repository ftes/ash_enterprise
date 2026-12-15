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
      # GAP: leaving an empty value out of a row (lukegalea/ash_a2ui#335). Until then why a
      # verdict is not known and what the check found are one field, which always has a value.
      fields [:wording, :found, :check]
      query :criteria
      context_filter mission_id: :mission
      require_context [:mission]

      row_layout do
        title :wording
        meta [:found, :check]
        columns 2
      end
    end

    component :table, :events do
      resource AshEnterprise.Execution.MissionEvent
      heading "What happened"
      description "The newest run, oldest first, as far as you may read it."
      hide_when_empty true
      # GAP: a timeline's moment in the reader's date format (lukegalea/ash_a2ui#333). Until
      # then a list in time order shows `at` as the page's other dates are shown.
      fields [:at, :what, :status]
      query :events
      context_filter mission_id: :mission
      require_context [:mission]

      row_layout do
        title :what
        badge :status
        meta [:at]

        badge_text waiting: "Waiting",
                   running: "Running",
                   succeeded: "Succeeded",
                   failed: "Failed",
                   cancelled: "Cancelled",
                   uncertain: "Not known"

        badge_tones uncertain: :warning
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
      # GAP: an unknown sign beside an unknown mark draws a second "?" (lukegalea/ash_a2ui#334).
      # The sign stays: it is what tells met from not met.
      sign {:calc, :met?}
      mark_words admitted: [yes: "Met", no: "Not met"], proposed: "Needs a person"
    end

    field :found do
      label "What the check found"
    end

    field :check do
      label "How it is checked"
    end

    field :at do
      label "When"
    end

    field :what do
      label "Event"
    end

    field :status do
      label "Status"
    end
  end
end
