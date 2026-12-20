defmodule AshEnterprise.Execution.Run do
  @moduledoc """
  One durable agent run (ADR 0056): the `AshAgent.Run` fragment on the platform base, in
  table `exec_agent_runs`. A run is rows and a trigger, not a process: the row is its own
  checkpoint, its messages are `AshEnterprise.Execution.Step` rows, and every tool call
  that is not an in-loop read is an `AshEnterprise.Execution.Invocation` row.

  ## What the fragment brings

  The attributes (the pinned `agent_version_id`, `executing_principal`, `status` and
  `blocked_on`, `step_seq`, the counters, the token budget and its holds, `deadline_at`,
  the lease), the lifecycle `queued → running → (waiting) → completed | failed |
  cancelled`, the actions (`start`, `claim_step`, `record_step`, `reserve`, `settle`,
  `extend`, `recover`, `request_cancel`, `step`) and the derived `needs_step`. See
  `AshAgent.Run`, `AshAgent.Run.Stepper` and `AshAgent.Run.Budget`.

  ## What this resource adds

    * **Tenancy and ownership.** Tenant-scoped and user-owned: `start` stamps the person
      who started the run as `owner_id`. Audited (every transition is an event), not
      temporal, no soft delete, and the fragment's state machine instead of the base's
      lifecycle.
    * **Who may do what.** `start` is self-service (ADR 0052): any active member may ask,
      and `AshEnterprise.Execution.Identity.run_principal/3` refuses anyone who does not
      hold the agent's start grant (`AshEnterprise.Security.AgentStartGrant`). The step's
      own writes (`claim_step`, `record_step`, `reserve`, `settle`, `recover`, `step`) are
      machinery-only: only the `oban` system actor reaches them. Reads, `request_cancel`
      and `extend` go through the grant union; a person reads the runs they started.
    * **The token budget (decision D14).** Tokens, as each `AshEnterprise.AI.ModelCall`
      reports them. Every model call holds what is left of the run's budget before it is
      made and is settled after it, under `optimistic_lock(:budget_lock)`, so holds never
      add up past the limit. A run with nothing left waits on its budget
      (`blocked_on: :budget`, `"token_budget"`) until someone who may write runs (an
      administrator) extends it, which queues it again.
    * **Who a run executes as.** The version's publish-time authority: the person who
      started it, or the automation principal the publisher named acting for them (ADR
      0043). Each step rebuilds that actor from grant rows; each tool call is requested
      as the person and runs as the run does.
    * **The model.** `AshEnterprise.Execution.AgentRuntime`: the in-zone profile only,
      through the guarded ReqLLM module, so every call is an `AshEnterprise.AI.ModelCall`
      named `run:<run id>:<step seq>`.
    * **Sealing.** `input` and `output` are sealed under the subject's erasure scope
      (ADR 0024), as an invocation's arguments are
      (`AshEnterprise.Execution.Changes.SealingScope`): a run that names the record it is
      about (`subject_type`, `subject_id`, read as the person starting it) is sealed
      under that record's scope when it has one, any other under the requester's own.
      The run's steps, and its tool calls that act on no sealed record, are sealed under
      the same scope, so shredding a subject's scope erases every copy a run made of
      them while the rows, their transitions and the audit chain stay.
    * **Correlation.** `start` records the correlation id and trace context it ran
      under; every step runs under them again, so a run's audited writes and spans join
      the request that started it.
    * **The `:step` trigger.** `start`, every record that leaves the run queued or
      waiting, and every invocation of the run that finishes
      (`AshAgent.Run.Changes.Wake`) enqueue it in their own transaction; its scheduler
      sweeps any run with a step to take whose job was lost. The action holds no
      transaction: it calls a model.
    * **Following a run.** Every update is published on `agent_runs:<id>`
      (`Ash.Notifier.PubSub`), so a page waiting on it is told when it moves.
    * **Telling a process.** A run that reaches a final state writes a CloudEvents envelope
      (`AshEnterprise.Execution.RunFinished`) in the same transaction, which a process
      waiting for it hears through the audit log. A run a process started names the
      instance (`process_instance_id`), and the `:cancel_with_instance` trigger cancels it
      when that instance is cancelled.
    * **A mission (ADR 0089).** A run started with `mission_id` works under an approved
      `AshEnterprise.Execution.Mission`: it is done when
      `AshEnterprise.Execution.Missions.DoneCondition` finds the mission's criteria met,
      and its `verdict` records what it found. A run waiting on `:review` is decided by a
      person with `decide`.
    * **Holding a run.** `pause` and `resume` are a person's acts (`human_only`, ADR 0059),
      by a grant to write runs: having started the run is not enough. The package refuses an
      automation principal and a call from inside an agent's work. A paused run claims no
      step; what it already asked for goes on, and so does its deadline (ADR 0056).
    * **Comments.** What people say about its steps is `AshEnterprise.Execution.Comment`,
      which nothing that runs reads.
    * **Giving a part of the task to another agent** (`AshAgent.Delegation`, ADR 0056). An
      agent whose published toolset holds `delegate` may start a child run, which has fewer
      tools, a share of the budget and the same person. `delegate` is self-service for a
      person's own run, and `AshEnterprise.Security.Checks.AgentDelegation` admits an
      automation principal acting for one; `hold_grant` and `settle_grant` are the
      package's own writes. A child is owned by the same person, keeps its parent's
      correlation id, is sealed under its parent's erasure scope
      (`AshEnterprise.Execution.Changes.SealingScope`) and names the process instance its
      parent does. It is a run like any other: every sweep, pause, cancellation and
      announcement here applies to it.
    * **A run's `budget_spent` includes its children's**, each from when it ended (until then
      its grant is held). Never add it up over a tree. The
      model calls (`AshEnterprise.AI.ModelCall`) are each run's own, and are what a total is
      taken from.
    * **The `:recover` trigger.** A running run whose lease expired (its worker died, or
      its model call failed) is queued again. Only the sweep finds them.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:start, :read, :delegate],
    human_only: [:pause, :resume],
    machinery_only: [
      :claim_step,
      :record_step,
      :reserve,
      :settle,
      :recover,
      :step,
      :hold_grant,
      :settle_grant
    ],
    extra_grants: [AshEnterprise.Security.Checks.AgentDelegation],
    notifiers: [Ash.Notifier.PubSub],
    extra_extensions: [AshCloak, AshOban, AshAgent.Effects],
    fragments: [AshAgent.Run, AshAgent.Delegation]

  alias AshEnterprise.Execution.AgentRuntime

  postgres do
    table "exec_agent_runs"
    repo AshEnterprise.Repo

    references do
      reference :erasure_scope, on_delete: :restrict
      reference :agent_version, on_delete: :restrict
      reference :process_instance, on_delete: :restrict
      reference :parent_run, on_delete: :restrict
    end

    # The sweeps' queries, across tenants, every minute.
    custom_indexes do
      index [:status, :lease_expires_at], all_tenants?: true
      # A run's children: read when it ends, and by everyone who looks at it.
      index [:parent_run_id]
      # A tree, read from any run of it (`AshEnterprise.ExecutionSources.Run`).
      index [:root_run_id]
      # The newest run of each mission, for the missions' pages (`Missions.Board`).
      index [:mission_id, :created_on]
    end
  end

  # Starting a child writes only here, in the transaction of the call that asked, and its own
  # calls are governed one by one. Not idempotent: a call that started a child is refused when
  # it runs again, so a retry after a crash starts no second one.
  effects do
    action :delegate,
      kind: :execute,
      destructive?: false,
      open_world?: false,
      intent: :execute,
      edits: [{AshEnterprise.Execution.Run, [:create, :update]}]
  end

  # Who follows a run: a page waiting on an answer
  # (`AshEnterprise.Assistant.Ask.topic/1`) hears each transition and step and reads the
  # run again as its person. The message only says the run moved.
  pub_sub do
    module AshEnterpriseWeb.Endpoint
    prefix "agent_runs"

    publish_all :update, [:id]
  end

  run do
    agent_version(AshEnterprise.Execution.AgentVersion)
    step(AshEnterprise.Execution.Step)
    invocation(AshEnterprise.Execution.Invocation)
    runtime(AgentRuntime)
    mission(AshEnterprise.Execution.Mission)
    done_condition(AshEnterprise.Execution.Missions.DoneCondition)
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes [:input, :output]
    encrypt_nil?(false)
  end

  changes do
    change set_attribute(:owner_id, actor(:id)), on: [:create]
    change set_attribute(:correlation_id, &AgentRuntime.correlation_id/0), on: [:create]
    change set_attribute(:traceparent, &AgentRuntime.traceparent/0), on: [:create]
    change AshEnterprise.Execution.Changes.SealingScope, on: [:create]
    change AshEnterprise.Execution.Changes.ProcessOrigin, on: [:create]

    # An eval or shadow run's bookkeeping says so on its audit event (ADR 0080):
    # its own `mode`, never a caller's context.
    change AshEnterprise.Platform.Changes.StampModeExecutionContext

    # A run that reaches a final state announces it to the processes waiting for it, in the
    # same transaction (`AshEnterprise.Execution.RunFinished`).
    change AshEnterprise.Execution.Changes.EmitRunFinished,
      where: [action_is([:claim_step, :record_step, :request_cancel])]

    # A coder run that completes keeps its workspace's change as its patch set, so the edit
    # set reads its file edits (ADR 0082). After the transaction: git does not run inside it.
    change AshEnterprise.Execution.Changes.RecordFilePatches,
      where: [action_is([:record_step])]

    change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: [:input, :output]},
      on: [:create, :update]
  end

  oban do
    # `lock_for_update? false`: see `AshEnterprise.Audit.EventLog`, "Lock order".
    triggers do
      # A run with a step to take: queued, or waiting on tool calls that have all
      # finished. The worker is unique per run while a job waits to run, not while one
      # runs: a step that leaves the run queued (its tools were reads it took in its
      # loop) enqueues the next from inside its own job. The claim inside `step` decides
      # when two jobs meet, and the loser ends before any model call.
      trigger :step do
        action :step
        where expr(needs_step)
        read_action :read
        queue :agent_runs
        scheduler_cron "* * * * *"
        max_attempts 3
        worker_opts unique: [period: :infinity, states: [:available, :scheduled, :retryable]]
        use_tenant_from_record? true
        actor_persister :none
        default_actor AshEnterprise.Platform.SystemActor.oban()
        worker_module_name AshEnterprise.Execution.Run.StepWorker
        scheduler_module_name AshEnterprise.Execution.Run.StepScheduler
      end

      # A worker died holding the lease, or its model call failed: queue the run again.
      # Nothing enqueues it; the sweep finds them.
      trigger :recover do
        action :recover
        where expr(status == :running and lease_expires_at <= now())
        read_action :read
        stream_with :full_read
        queue :agent_runs
        scheduler_cron "* * * * *"
        max_attempts 3
        lock_for_update? false
        use_tenant_from_record? true
        actor_persister :none
        default_actor AshEnterprise.Platform.SystemActor.oban()
        worker_module_name AshEnterprise.Execution.Run.RecoverWorker
        scheduler_module_name AshEnterprise.Execution.Run.RecoverScheduler
      end

      # A process instance that was cancelled takes the runs it started with it. A run a
      # call-activity child started is found by its own instance's status, which becomes
      # `cancelled` when cancelling the parent cascades to its children (ash_bpmn B3, ADR 0056).
      trigger :cancel_with_instance do
        action :request_cancel

        where expr(
                status in [:queued, :running, :waiting] and
                  exists(process_instance, status == :cancelled)
              )

        read_action :read
        queue :agent_runs
        scheduler_cron "* * * * *"
        max_attempts 3
        lock_for_update? false
        use_tenant_from_record? true
        actor_persister :none
        default_actor AshEnterprise.Platform.SystemActor.oban()
        worker_module_name AshEnterprise.Execution.Run.CancelWithInstanceWorker
        scheduler_module_name AshEnterprise.Execution.Run.CancelWithInstanceScheduler
      end
    end
  end

  attributes do
    attribute :process_instance_id, :uuid do
      public? true
      description "The process instance that started the run, when one did."
    end
  end

  relationships do
    belongs_to :process_instance, AshEnterprise.Bpmn.Instance do
      public? true
      define_attribute? false
      description "The process instance that started the run, when one did."
    end

    belongs_to :erasure_scope, AshEnterprise.Erasure.Scope do
      public? true
      description "The erasure scope `input`, `output` and the steps' `parts` are sealed under."
    end

    belongs_to :agent_version, AshEnterprise.Execution.AgentVersion do
      public? true
      define_attribute? false
      description "The version the run is pinned to."
    end

    belongs_to :parent_run, __MODULE__ do
      public? true
      define_attribute? false
      description "The run that started this one, when one did."
    end

    has_many :child_runs, __MODULE__ do
      public? true
      destination_attribute :parent_run_id
      sort created_on: :asc
      description "The runs this one started."
    end

    has_many :steps, AshEnterprise.Execution.Step do
      public? true
      sort seq: :asc
      description "The run's journal, in order."
    end

    has_many :invocations, AshEnterprise.Execution.Invocation do
      public? true
      description "The run's tool calls that are not in-loop reads."
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    transform(:variables, :replace, value: "{}")
    # A done-condition's reasons can quote a call's arguments.
    transform(:verdict, :replace, value: "{}")

    keep(:envelope,
      because:
        "the mission's meters copied onto the run: token and tool-call limits and a deadline, numbers only"
    )

    keep(:delegation,
      because:
        "what narrowed a child run: its tools' names and digests, the mission's write scope (action names) and its meters, numbers"
    )

    keep(:delegated,
      because: "what a run gave its children of its budget: run ids and meters, numbers only"
    )

    keep(:encrypted_input,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:encrypted_output,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )
  end
end
