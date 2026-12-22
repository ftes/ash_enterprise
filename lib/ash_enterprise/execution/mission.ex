defmodule AshEnterprise.Execution.Mission do
  @moduledoc """
  A mission (ADR 0089): the goal-bound unit of agent work, the `AshAgent.Mission` fragment
  on the platform base, in table `exec_agent_missions`. It binds a goal held as acceptance
  criteria and their lock, an envelope, a write scope and an agent version, and a person
  approves it. A run started with its `mission_id` (`AshEnterprise.Execution.Run`) is done
  when `AshEnterprise.Execution.Missions.DoneCondition` finds the criteria met, not when
  its answer casts.

  ## What the fragment brings

  The goal (`goal_item`, `goal_version`, `criteria`, `criteria_lock`), the envelope's four
  meters, `write_scope`, the pinned `agent_key` and `agent_version_id`, the subject, the
  approval (`approved_by`, `approved_at`, `approval_digest`), the pins an approval records
  (`code_revision`, `policy_version`, `evaluator_suite`, answered by
  `AshEnterprise.Execution.Missions.Pins`) and the actions `define`,
  `approve`, `revise` and `retire`. See `AshAgent.Mission` and `AshAgent.Mission.Approval`.

  ## What this resource adds

    * **Tenancy and ownership.** Tenant-scoped and user-owned: `define` stamps the person
      who wrote it as `owner_id`. Audited, not temporal, no soft delete.
    * **Who may do what.** Defining a mission and reading one's own is self-service
      (ADR 0052); approving, revising and retiring one change an existing row, so they go
      through the grant union (write on missions). `approve` is also `human_only`
      (ADR 0059): no system actor and no automation principal reaches it, and the fragment
      refuses an approval asked for from inside an agent's work.
    * **The criteria.** Each criterion is an `ash_acceptance` agent-run criterion
      (`AshAcceptance.AgentRun.Criterion`): one with an `"observe"` list is checked over
      what a run recorded, one that names a `"journey"` by the journey's approved run, and
      any other is judged. `AshEnterprise.Execution.Missions.criteria_lock/1` computes the
      lock a mission binds.

  A Quality suite run defines and approves one mission per case, as the person who starts
  it (`AshEnterprise.Quality.Changes.StartCases`).
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:define, :read],
    human_only: [:approve],
    fragments: [AshAgent.Mission]

  postgres do
    table "exec_agent_missions"
    repo AshEnterprise.Repo

    references do
      reference :agent_version, on_delete: :restrict
    end
  end

  mission do
    execution_identity(AshEnterprise.Execution.Identity)
    pins(AshEnterprise.Execution.Missions.Pins)
  end

  changes do
    change set_attribute(:owner_id, actor(:id)), on: [:create]
  end

  relationships do
    belongs_to :agent_version, AshEnterprise.Execution.AgentVersion do
      public? true
      define_attribute? false
      description "The version every run of the mission pins."
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    transform(:approved_by, :replace, value: "{}")
    # A criterion's wording and its expectations are written by a person and may name one.
    # The column is `jsonb[]`: `{}` is its empty array.
    transform(:criteria, :replace, value: "{}")

    keep(:write_scope,
      because:
        "the action targets and path globs a mission may change: configuration, no person's data"
    )
  end
end
