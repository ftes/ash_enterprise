defmodule AshEnterprise.Execution.Workspace do
  @moduledoc """
  The isolated checkout an agent run works in, and its lease (ADR 0056, "A workspace is a
  row"): the `AshAgent.Workspace` fragment on the platform base, in table
  `exec_agent_workspaces`. `creating -> ready -> torn_down`, or `creating -> failed`.

    * **Machinery makes and removes the checkout**; this row records it. `provision`,
      `mark_ready`, `mark_failed` and `tear_down` are `machinery_only`, so a person never
      says a checkout exists.
    * **Owner from the run**, or from the mission when the run has not started yet
      (`AshEnterprise.Execution.Changes.FromRunId`); a workspace that names neither is refused.
    * **Audited**: each transition is an event. The row holds a path and a ref, not what is
      in the checkout.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:read],
    machinery_only: [:provision, :mark_ready, :mark_failed, :tear_down],
    fragments: [AshAgent.Workspace]

  postgres do
    table "exec_agent_workspaces"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :mission, on_delete: :restrict
    end

    custom_indexes do
      index [:run_id]
      index [:mission_id]
    end
  end

  changes do
    change AshEnterprise.Execution.Changes.FromRunId, on: [:create]
  end

  relationships do
    belongs_to :run, AshEnterprise.Execution.Run do
      public? true
      define_attribute? false
    end

    belongs_to :mission, AshEnterprise.Execution.Mission do
      public? true
      define_attribute? false
    end
  end
end
