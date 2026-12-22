defmodule AshEnterprise.Execution.Objection do
  @moduledoc """
  What a gate objected to in an agent run's work, and what became of it (ADR 0056, "A
  workspace is a row"): the `AshAgent.Objection` fragment on the platform base, in table
  `exec_agent_objections`. A `:nudge` lets the run go on; a `:block` does not.

    * **Raised and heeded by machinery.** `raise_objection` and `heed` are
      `machinery_only`: the gate raises, and the run changing course closes it.
    * **Set aside by a person.** `override` is `human_only`, and an update, so it takes a role
      grant (ADR 0052): no system actor and no automation principal sets an objection aside,
      and it needs a written reason. The person is recorded as `resolved_by` from the actor,
      never from input.
    * **Owner from the run** (`AshEnterprise.Execution.Changes.FromRunId`).
    * **Audited**: raising, heeding and overriding are events. The row holds a gate's name,
      a path, a reason and markers, which are the gate's own text, not what the run held.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:read],
    human_only: [:override],
    machinery_only: [:raise_objection, :heed],
    fragments: [AshAgent.Objection]

  postgres do
    table "exec_agent_objections"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :tool_call, on_delete: :restrict
    end

    custom_indexes do
      index [:run_id]
    end
  end

  changes do
    change AshEnterprise.Execution.Changes.FromRunId, on: [:create]
    change set_attribute(:resolved_by, actor(:id)), where: action_is(:override)
  end

  relationships do
    belongs_to :run, AshEnterprise.Execution.Run do
      public? true
      define_attribute? false
    end

    belongs_to :tool_call, AshEnterprise.Execution.ToolCall do
      public? true
      define_attribute? false
    end
  end
end
