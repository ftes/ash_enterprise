defmodule AshEnterprise.Planning.Candidate do
  @moduledoc """
  One candidate plan a run proposed (ADR 0062): `AshPlanning.Fragment.Candidate` on
  the platform base, in table `planning_candidates`. A candidate is a proposal, never an
  operational fact: no operational resource reads this table, so an unapplied candidate is
  inert.

  The fragment supplies the contract: the run and index, the sealed assignments, the
  unresolved obligations (ids and reason codes only), and the check, freshness and
  disposition axes kept apart, with the guards on which moves are allowed from which state.

  ## Who may do what (ADR 0059)

    * `propose`, `record_check`, `mark_stale` and `supersede` are **machinery-only**: the
      solve job and the check pipeline write them, as the `oban` system actor, and no grant
      row reaches them.
    * `approve`, `reject` and `apply` are **human-only**: neither engine bypass nor the
      system-actor bypass reaches them, so only the calling person's own grants authorize
      one. A person's decision is never made by machinery, and an agent reaches `apply` only
      through a governed invocation a person approves.
    * `read` is a self-service read bounded to the actor's own candidates, and `fork_world` a
      self-service act over their own runs: it asks for a plan under a new scenario, has it
      solved, and answers with its ref (`AshEnterprise.Planning.Actions.ForkScenario`, ADR 0080).

  ## Apply and preview

  `apply` runs the package's apply (`AshPlanning.Changes.ApplyCandidate`) with the run's
  model, `AshEnterprise.Planning.PersonalWeek`: the candidate re-read `FOR UPDATE`, the one
  fence (`AshPlanning.Fence`: every input as it is now against the snapshot, on status,
  version number and content hash, and an input that appeared or went missing), the writes as
  the approving person, and the settlement of a refused apply (`mark_stale` by the machinery,
  then `reject` by the person). `preview_status`, `preview_schedules` and
  `preview_unschedules` are what applying it now would write, computed without writing
  (`AshEnterprise.Planning.Calculations.Preview`).

  ## Ownership and sealing

  User-owned, and `propose` takes its owner and erasure scope from its run
  (`AshEnterprise.Planning.Changes.ScopeAndOwner`), never from input: the person who asked for
  the plan reads, approves and applies its candidates under the same owner grants. The
  assignments are sealed under the run's scope; once it is shredded they read as erased while
  the row's axes and its audit chain stay. Rows are never destroyed.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Planning,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:read, :fork_world],
    machinery_only: [:propose, :record_check, :mark_stale, :supersede],
    human_only: [:approve, :reject, :apply],
    extra_extensions: [AshCloak],
    fragments: [AshPlanning.Fragment.Candidate]

  alias AshEnterprise.Planning.Changes

  postgres do
    table "planning_candidates"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :erasure_scope, on_delete: :restrict
    end
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes [:assignments]
    encrypt_nil?(false)
  end

  changes do
    change {Changes.ScopeAndOwner, from: :run}, on: [:create]

    change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: [:assignments]},
      on: [:create, :update]

    change AshEnterprise.Planning.Changes.StampExecutionContext

    # The package locks the candidate, and `PersonalWeek` the sources, before the apply
    # writes anything audited.
    change AshEnterprise.Audit.Changes.AuditLockFirst,
      on: [:update],
      where: action_is(:apply)

    change {AshPlanning.Changes.ApplyCandidate,
            models: [AshEnterprise.Planning.PersonalWeek],
            machinery_actor: {AshEnterprise.Platform.SystemActor, :oban, []},
            unseal: {AshEnterprise.Planning.SnapshotBuilder, :unseal, []}},
           on: [:update],
           where: action_is(:apply)
  end

  actions do
    action :fork_world, :string do
      description "Ask for a plan like one of the actor's own under a new scenario, and return the scenario's ref."

      argument :from, :string do
        description "The ref of the scenario to start from. Nil for the actor's newest operational run."
      end

      # The run and the job that solves it are written together or not at all.
      transaction? true
      run AshEnterprise.Planning.Actions.ForkScenario
    end
  end

  calculations do
    calculate :preview_status,
              :atom,
              {AshEnterprise.Planning.Calculations.Preview, part: :status} do
      public? true
      constraints one_of: [:ready, :stale, :decided, :no_preview, :erased, :unreadable, :scenario]

      description "Whether applying the candidate now has a preview, and why not when it has none."
    end

    calculate :preview_schedules,
              :integer,
              {AshEnterprise.Planning.Calculations.Preview, part: :schedules} do
      public? true
      description "How many tasks applying the candidate now would place. Nil without a preview."
    end

    calculate :preview_unschedules,
              :integer,
              {AshEnterprise.Planning.Calculations.Preview, part: :unschedules} do
      public? true

      description "How many tasks applying the candidate now would take off the calendar. Nil without a preview."
    end
  end

  relationships do
    belongs_to :run, AshEnterprise.Planning.Run do
      public? true
      define_attribute? false
      description "The run that proposed the candidate."
    end

    belongs_to :erasure_scope, AshEnterprise.Erasure.Scope do
      allow_nil? false
      public? true
      description "The run's scope, which `assignments` is sealed under."
    end

    has_many :check_results, AshEnterprise.Planning.CheckResult do
      public? true
      description "Every check of the candidate, oldest first."
      sort inserted_at: :asc
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:encrypted_assignments,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )
  end
end
