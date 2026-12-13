defmodule AshEnterprise.SystemOne.InductionCheckpoint do
  @moduledoc """
  The durable checkpoint of one induction research walk (the synthesis
  plan's S4 harness): the frontier, seen keys, budgets and counters of an
  `AshInduction.Search` walk, saved by machinery after every generation, so
  a killed process resumes instead of restarting.

  One row per `(space, run_ref)`, updated in place as the walk advances —
  this is state, not history; the history a reviewer reads is the proposal
  the completed run files (ADR 0079) and its held-out measure. `state`
  carries the kernel's resumable snapshot: plain data (the frontier as
  detector maps with their scores, seen keys, budgets, counters), no record
  values and nothing a person wrote, so the greenmask copy keeps it.

  Resume is bit-for-bit deterministic (proposer seeds derive from
  `(seed, generation, proposer)`; the restored frontier makes generation
  N+1 identical to an uninterrupted walk's), which is why the row may be
  machine-updated: an update that disagreed with the walk would be a harness
  bug, and the pass bar kills the harness on exactly that.

  `state` holds every candidate of the walk, and a candidate is made of pieces of
  the recorded cases. A grant on walks says nothing about those, so no person reads
  it and no grant opens it: `AshEnterprise.Induction.ReviewCase` and
  `AshEnterprise.Induction.CandidateOutcome` give a walk to a reader who may read
  every one of its cases. A person reads the rest of the row.

  Writes are machinery (the Oban job that ran the walk). `:audit` is never a
  status: a run stops, completes, or is still going.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_induction_checkpoints"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :space, :run_ref],
        unique: true,
        name: "system_one_induction_checkpoints_space_run_idx"
    end
  end

  # ADR 0032: the state is the kernel's resumable snapshot — frontier maps
  # with scores, seen keys, budgets, counters; no record values anywhere.
  greenmask do
    keep(:state,
      because: "the kernel's resumable snapshot; detector specs and scores; no record values"
    )
  end

  attributes do
    uuid_primary_key :id

    attribute :space, :string do
      allow_nil? false
      public? true
      description "Which search space the walk belongs to, e.g. \"laws\"."
    end

    attribute :run_ref, :string do
      allow_nil? false
      public? true

      description "The walk's stable identity: the same reference before and after a kill, so the retry resumes instead of restarting."
    end

    attribute :seed, :integer do
      allow_nil? false
      public? true
      description "The walk's deterministic seed."
    end

    attribute :generation, :integer do
      allow_nil? false
      public? true
      default 0
      description "The last generation the saved snapshot includes."
    end

    attribute :state, :map do
      allow_nil? true
      public? true
      filterable? false
      sortable? false

      description "The kernel's resumable snapshot (AshInduction.Search.resumable_state/1), plain data."
    end

    attribute :status, :atom do
      allow_nil? false
      public? true
      default :running
      constraints one_of: [:running, :stopped, :completed]

      description "running: the walk is going. stopped: a kill left it resumable. completed: a stop reason ended it."
    end

    attribute :stop_reason, :string do
      allow_nil? true
      public? true

      description "Why a completed walk ended (generations_exhausted, early_stop, budget_exhausted)."
    end

    attribute :result_digest, :string do
      allow_nil? true
      public? true

      description "SHA-256 over the completed frontier's canonical keys and scores: the identity a resumed walk must reproduce."
    end

    attribute :recorded_by, :string do
      allow_nil? false
      public? true
      default "ash_induction"
      description "The machinery that saved the checkpoint."
    end

    create_timestamp :opened_at
    update_timestamp :saved_at
  end

  identities do
    identity :unique_space_run, [:space, :run_ref]
  end

  policies do
    # Checkpointing is machinery the platform may run on its own.
    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if AshPlatform.Security.Checks.RoleGrant
      authorize_if AshPlatform.Security.Checks.SharedWithActor
      authorize_if AshPlatform.Security.Checks.HierarchyGrant
    end
  end

  field_policies do
    field_policy :state do
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    read :read do
      primary? true
    end

    read :for_ref do
      description "The one checkpoint of a walk."
      argument :space, :string, allow_nil?: false
      argument :run_ref, :string, allow_nil?: false
      get? true

      filter expr(space == ^arg(:space) and run_ref == ^arg(:run_ref))
    end

    create :open do
      description "Opens a walk's checkpoint: generation 0, status running, no state yet."
      accept [:space, :run_ref, :seed, :recorded_by]
    end

    update :save do
      description "Machinery saves the walk's latest resumable snapshot. Each save announces the checkpoint; the last one announces completion."

      accept [:generation, :state, :status, :stop_reason, :result_digest, :recorded_by]

      emit AshEnterprise.Induction.Signals, :run_checkpointed,
        fields: [space: :space, run_ref: :run_ref, generation: :generation],
        description: "Every save of a walk's resumable snapshot, including the final one."

      emit AshEnterprise.Induction.Signals, :run_completed,
        fields: [
          space: :space,
          run_ref: :run_ref,
          stop_reason: :stop_reason,
          result_digest: :result_digest
        ],
        where: [present(:stop_reason)],
        description: "Only a save that closes the walk carries a stop reason."
    end
  end
end
