defmodule AshEnterpriseWeb.A2ui.PlanningUI do
  @moduledoc """
  Planning review (ADR 0061): the candidate plans a solve run proposed, newest
  first, each with its three kept-apart axes — check outcome, freshness and
  disposition — and the person's decision: Approve, Reject, Apply.

  Read-only over structural fields. The sealed `assignments` are never listed;
  the unresolved obligations are ids and reason codes only. A candidate's
  detail names its run, and the run's preparation and solve axes, optimality,
  world and `complete?` read from the run's own detail context.

  Every button runs the candidate's `human_only` update (`:approve`,
  `:reject`, `:apply`) as the clicking person, under their own grants: neither
  the engine nor the system-actor bypass reaches them, and the resource's
  guards refuse `approve`/`apply` unless the check is `:correct` and the
  candidate `:current`. `:apply` runs the package's apply: the fence over
  every snapshot input and the writes to the person's tasks, in one
  transaction. A candidate's detail shows what applying it now would write
  (the preview counts) or why there is no preview (stale, decided, erased).
  Reads are the self-service reads, bounded to the signed-in person's own runs
  and candidates in their tenant.

  It can be read in a scenario (`?world=plan:<scenario_ref>`, `AshEnterprise.Worlds`): the
  runs and candidates are then that scenario's only, Approve and Reject mark its own
  candidates, and Apply is not offered, since a scenario is never applied (ADR 0080). "Plan a
  scenario from here" asks for a plan under a new one, which the solver then works on. The
  run says which run and scenario it is a copy of, and how far it has got: `standing` in a
  word, beside why its solve ended. The page does not follow a solve, so it says to reload. On the live page both kinds are
  listed, told apart by the World column.

  Known Atlas gap: the per-CheckResult breakdown (checker verdict vs
  independent-validator verdict, with outputs) has no detail component — only
  the aggregate `check_status` renders on the candidate. The breakdown needs a
  nested detail surface on the CheckResult resource; until that part exists in
  the Atlas kit, the aggregate status is the review surface.

  Served at `/app/planning`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Planning.Candidate
    surface_id "planning"
    title "Planning review"
    record_label "candidate plan"

    context :candidate do
      resource AshEnterprise.Planning.Candidate
      picker false
    end

    context :run do
      resource AshEnterprise.Planning.Run
      picker false
    end

    query :candidates do
      sortable [:created_on, :index]
      filters [:disposition, :check_status, :freshness, :run_id]
      default_sort created_on: :desc
      page_size 25
      max_page_size 100

      empty_state title: "No candidate plans",
                  message:
                    "A plan appears here once its run is solved and checked. The runs below say how far each has got; reload the page to follow one."
    end

    query :runs do
      sortable [:created_on]
      filters [:solve_status, :preparation_status, :world, :optimality]
      default_sort created_on: :desc
      page_size 25
      max_page_size 100
    end

    component :table, :candidates do
      fields [:index, :check_status, :freshness, :disposition, :world, :run_id, :created_on]
      read_action :read
      query :candidates
      row_actions [:approve, :reject, :apply]
      select_context :candidate
    end

    component :table, :runs do
      fields [
        :standing,
        :outcome_reason,
        :world,
        :forked_from_run_id,
        :preparation_status,
        :solve_status,
        :optimality,
        :complete?,
        :created_on
      ]

      read_action :read
      query :runs
      resource AshEnterprise.Planning.Run
      select_context :run
    end

    component :detail, :candidate_detail do
      context :candidate
      no_record_text "Choose a candidate plan to see it here."

      fields [
        :index,
        :run_id,
        :check_status,
        :freshness,
        :disposition,
        :unresolved_obligations,
        :preview_status,
        :preview_schedules,
        :preview_unschedules,
        :applied_by_actor_id
      ]
    end

    component :detail, :run_detail do
      context :run
      no_record_text "Choose a run to see it here."

      fields [
        :standing,
        :outcome_reason,
        :forked_from_run_id,
        :forked_from_scenario_ref,
        :preparation_status,
        :solve_status,
        :complete?,
        :optimality,
        :world,
        :scenario_ref,
        :snapshot_digest,
        :knowledge_cutoff,
        :unresolved_inputs
      ]
    end

    action :approve do
      label "Approve"
      visible_when disposition: :proposed, check_status: :correct, freshness: :current
      refreshes [:candidates]
    end

    action :reject do
      label "Reject"
      tone :danger
      visible_when disposition: [:proposed, :approved]
      refreshes [:candidates]
    end

    action :apply do
      label "Apply"
      # A scenario's plan is never applied (ADR 0080): the action refuses it too.
      visible_when disposition: :approved,
                   check_status: :correct,
                   freshness: :current,
                   world: :operational

      refreshes [:candidates]
    end

    action :fork_world do
      label "Plan a scenario from here"
    end

    field :index do
      label "Candidate"
    end

    field :check_status do
      label "Check"
    end

    field :freshness do
      label "Freshness"
    end

    field :disposition do
      label "Decision"
    end

    field :run_id do
      label "Run"
    end

    field :created_on do
      label "Proposed"
    end

    field :unresolved_obligations do
      label "Unresolved"
    end

    field :preview_status do
      label "Preview"
    end

    field :preview_schedules do
      label "Would place"
    end

    field :preview_unschedules do
      label "Would unschedule"
    end

    field :applied_by_actor_id do
      label "Applied by"
      link {:users, :applied_by_actor_id}
    end

    field :preparation_status do
      label "Preparation"
    end

    field :solve_status do
      label "Solve"
    end

    field :optimality do
      label "Optimality"
    end

    field :complete? do
      label "Complete"
    end

    field :world do
      label "World"
    end

    field :scenario_ref do
      label "Scenario"
    end

    field :standing do
      label "Standing"

      # A badge does not wrap, and a phone has room for about 28 characters.
      badge_text waiting: "Waiting for the solver",
                 needs_input: "An input is missing",
                 solving: "Being solved",
                 solved: "Solved",
                 no_plan: "No plan fits",
                 not_solved: "Not solved",
                 cancelled: "Cancelled"

      badge_tones waiting: :info,
                  needs_input: :warning,
                  solving: :info,
                  solved: :success,
                  no_plan: :warning,
                  not_solved: :danger
    end

    field :forked_from_run_id do
      label "Copy of run"
    end

    field :forked_from_scenario_ref do
      label "Copied from scenario"
    end

    field :outcome_reason do
      label "Why it ended"

      badge_text model_missing: "No model file on this server",
                 resource_governor_unavailable: "No prlimit on this server",
                 memory_limit: "Out of memory",
                 backend_error: "Solver failed or is missing",
                 time_limit: "Out of time",
                 solution_timeout: "Out of time",
                 fzn_timeout: "Out of time",
                 lease_lost: "The server stopped",
                 orphan_swept: "The server stopped",
                 heavy_solve_busy: "The solver was busy"
    end

    field :snapshot_digest do
      label "Snapshot digest"
    end

    field :knowledge_cutoff do
      label "Knowledge cutoff"
    end

    field :unresolved_inputs do
      label "Unresolved inputs"
    end
  end
end
