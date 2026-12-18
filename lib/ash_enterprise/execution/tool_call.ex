defmodule AshEnterprise.Execution.ToolCall do
  @moduledoc """
  The journal of an agent run's tool calls (ADR 0056, "A workspace is a row"): the
  `AshAgent.ToolCall` fragment on the platform base, in table `exec_agent_tool_calls`. One
  row for each call a run made in a workspace, numbered in order, never changed.

  ## What this resource adds

    * **Written by machinery.** `record` is `machinery_only`: the host's tool layer calls it
      as each call ends. There is no update and no destroy.
    * **Ownership from the run.** `owner_id` is the run's
      (`AshEnterprise.Execution.Changes.FromRunId`), so the person who started a run reads
      its calls through the grants that let them read the run.
    * **Sealing.** `args` and `result` are sealed under the run's erasure scope (ADR 0024),
      as a step's parts are. What a call was (`tool`, `status`, `paths`, `seq`) stays.
    * **Not audited** (`audit?: false`): the journal is the append-only content ledger, as
      `AshEnterprise.Execution.Step` is.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    lineage?: false,
    self_service: [:read],
    machinery_only: [:record],
    extra_extensions: [AshCloak],
    fragments: [AshAgent.ToolCall]

  postgres do
    table "exec_agent_tool_calls"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :workspace, on_delete: :restrict
      reference :erasure_scope, on_delete: :restrict
    end

    custom_indexes do
      index [:run_id]
      index [:workspace_id]
    end
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes [:args, :result]
    encrypt_nil?(false)
  end

  changes do
    change AshEnterprise.Execution.Changes.FromRunId, on: [:create]

    change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: [:args, :result]},
      on: [:create]
  end

  relationships do
    belongs_to :run, AshEnterprise.Execution.Run do
      public? true
      define_attribute? false
    end

    belongs_to :workspace, AshEnterprise.Execution.Workspace do
      public? true
      define_attribute? false
    end

    belongs_to :erasure_scope, AshEnterprise.Erasure.Scope do
      public? true
    end
  end

  greenmask do
    keep(:encrypted_args,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_result,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )
  end
end
