defmodule AshEnterprise.Execution.Checkpoint do
  @moduledoc """
  Where an agent run stood at a point, kept so it can be understood and restarted from
  (ADR 0056, "A workspace is a row"): the `AshAgent.Checkpoint` fragment on the platform
  base, in table `exec_agent_checkpoints`. Numbered in order, never changed. A restart is a
  `:restart` checkpoint, so the count of restarts is the count of those rows.

    * **Written by machinery** (`record` is `machinery_only`), owner from the run
      (`AshEnterprise.Execution.Changes.FromRunId`).
    * **Sealed.** The seven fields say what the run was working on, so all of them are sealed
      under the run's erasure scope (ADR 0024). `kind`, `seq` and when stay.
    * **Not audited** (`audit?: false`): it is a ledger of its own.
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
    fragments: [AshAgent.Checkpoint]

  @sealed [
    :goal,
    :acceptance,
    :changes,
    :tests_run,
    :failed_hypotheses,
    :open_uncertainties,
    :next_action
  ]

  postgres do
    table "exec_agent_checkpoints"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :workspace, on_delete: :restrict
      reference :erasure_scope, on_delete: :restrict
    end

    custom_indexes do
      index [:run_id]
    end
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes @sealed
    encrypt_nil?(false)
  end

  changes do
    change AshEnterprise.Execution.Changes.FromRunId, on: [:create]
    change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: @sealed}, on: [:create]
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
    keep(:encrypted_goal,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_acceptance,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_changes,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_tests_run,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_failed_hypotheses,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_open_uncertainties,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_next_action,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )
  end
end
