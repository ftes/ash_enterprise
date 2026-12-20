# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :mdex_native, syntax_highlighter: :lumis
# No Cinder theme is configured: no page renders a Cinder table today, and its
# daisy_ui theme went with daisyUI (ADR 0050). A Cinder table added later needs
# a theme written in the design-system tokens (a `use Cinder.Theme` module).
config :ash_oban, pro?: false

# The standards standing check (JS-11): off by default, so the entry is a
# no-op until `enabled: true`. The worker compiles only where ash_agent_tools
# is loaded (dev and test), so a production build has no entry for it.
standing_cron = "17 * * * *"

standing_crontab =
  if config_env() == :prod,
    do: [],
    else: [{standing_cron, AshEnterprise.Standards.StandingWorker}]

config :ash_enterprise, AshEnterprise.Standards.StandingWorker,
  enabled: false,
  root: nil,
  tenant: "dogfood",
  limit: nil,
  cron: standing_cron

# The evaluation tenant (`AshEnterprise.Quality.Evaluation`): the `unique_name` of the one
# synthetic organization whose suite runs' answers the in-zone judge grades. Unset, nothing
# is graded anywhere. `config/runtime.exs` sets it from QUALITY_EVALUATION_TENANT.
config :ash_enterprise, AshEnterprise.Quality.Evaluation, tenant: nil

config :ash_enterprise, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  # `:bpmn` is where the process engine runs. Every token advance, every timer and the
  # trigger sweep are jobs on it, so a stuck queue is a stuck process rather than a
  # slow one -- which is why it is separate from `:default` and not sharing its budget with
  # whatever else the application enqueues.
  #
  # `:ash_strangler_ledger` drains the change ledger the legacy trigger writes. It is its own
  # queue because one poison legacy row rolls its batch back and retries: a queue shared with
  # anything latency-sensitive would inherit that backoff.
  #
  # `:system_one` runs the System One service tasks (the adjudication
  # orchestrator, AST-152) — model-bound work that must never run in a
  # request, a guard path or a policy check (law 3). Its own budget so a slow
  # instrument lane cannot starve token advances.
  #
  # `:execution` runs governed invocations (ADR 0055): one job per ready invocation, each of
  # which runs an action on someone's behalf. Its own budget, so a slow target cannot hold up
  # token advances or syncs.
  #
  # `:agent_runs` runs agent run steps: one job per step, each holding one model call. Its own
  # budget, so a slow model cannot hold up the invocations those steps request.
  #
  # `:quality` finishes agent evaluation suite runs (ADR 0058): one scoring job per suite run
  # whose cases have all finished.
  queues: [
    default: 10,
    bpmn: 10,
    ash_strangler_ledger: 10,
    ingestion: 5,
    system_one: 5,
    mdm: 10,
    execution: 10,
    agent_runs: 5,
    quality: 2,
    planning: 3,
    webhooks: 5,
    induction: 2
  ],
  repo: AshEnterprise.Repo,
  plugins: [
    # Rescues jobs left `executing` by a node that died mid-flight. Without it they stay that
    # way forever: `drain_queue` does not pick them up, no other node will claim them, and a
    # process whose advance was orphaned simply stops -- silently, which for a *durable*
    # process engine is the one failure mode that must not be possible. Found by killing a
    # seed run mid-drain and watching three instances stick.
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(5)},
    # Retention. Without a Pruner `oban_jobs` grows forever, and this application feeds it
    # steadily: a cron job per tenant every minute, plus a row for every token advance and
    # every timer. Naming `plugins:` at all suppresses Oban's defaults, so the absence here
    # was not "the default retention" -- it was none.
    #
    # Seven days, not the 60-second default, and the number is a decision rather than a
    # preference. Oban's Pruner deletes `completed`, `cancelled` and `discarded` rows, which
    # for a process engine is exactly the history someone asks about after an incident: *was
    # that escalation cancelled, or did it fire?* A week is long enough to answer that from
    # the job table during the window anyone is still asking.
    #
    # It is deliberately **not** the audit trail. `AshEnterprise.Audit.EventLog` is, and the
    # engine's own `ProcessEvent` rows are; both are permanent and neither is pruned. A job
    # row is execution substrate, and seven days of it is an operational convenience, not a
    # record we promise anybody.
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
    {Oban.Plugins.Cron,
     crontab:
       [
         # The trigger sweep is the *driver*, not a safety net: the nudge on the audit log is
         # non-transactional and can be lost, so this is what guarantees an event is eventually
         # dispatched. Every minute, one job per tenant that has a published, enabled
         # subscription (the fan-out reads `config :ash_bpmn, trigger_tenants`).
         #
         # Spelled as the literal tuple `AshBpmn.Triggers.SweepWorker.cron_entry()` returns
         # rather than by calling it: this file is evaluated before dependencies are compiled,
         # so a function call into a dep would break the cold `mix setup` path.
         {"* * * * *", AshBpmn.Triggers.CronSweep, queue: :bpmn, max_attempts: 1},
         # The engine's other sweep is a safety net: it hands on a step whose job is gone
         # (cancelled, or spent before the step was claimed), and leaves alone every step that
         # still has one and every parked wait
         # (test/ash_enterprise/durability/stranded_step_test.exs). Every five minutes, because
         # that is how long a dead worker's claim lasts and how long the Lifeline above waits,
         # so a shorter tick would mostly find work those two are about to give back. On the
         # engine's own queue: it takes one of ten slots for well under a second, and when that
         # queue is stopped nothing it handed on would run either. One that could not hand
         # everything on ends as a failed job, and the next tick tries again.
         {"*/5 * * * *", AshBpmn.Runtime.SweepWorker, queue: :bpmn, max_attempts: 1},
         # MDM-7: noncompliant findings open their stewardship tasks on the
         # drain cadence (idempotent; a golden already running an instance is
         # skipped).
         {"*/5 * * * *", AshEnterprise.Mdm.QualityStewardshipWorker,
          queue: :mdm, max_attempts: 3},
         # PROD-9: newly projected people feed MDM's cross-source resolution
         # (one job per tenant that turned it on; idempotent).
         {"*/15 * * * *", AshEnterprise.Mdm.People.SweepWorker, queue: :mdm, max_attempts: 3},
         # The ledger sweep is the *recovery net*, not the driver: the ledger trigger's
         # pg_notify wakes the drain worker promptly, and a wake lost while the listener was
         # down is caught here. Every five minutes; the worker's `unique: [period: 30]`
         # collapses the overlap with wake-driven jobs.
         {"*/5 * * * *", AshEnterprise.Ledger.UserDrainWorker,
          queue: :ash_strangler_ledger, max_attempts: 1},
         # The audit of that path, nightly: legacy vs view vs `projected_users`, repairing
         # what disagrees and reporting counts and key ranges (see the worker's moduledoc).
         {"23 3 * * *", AshEnterprise.Legacy.ReconcileWorker,
          queue: :ash_strangler_ledger, max_attempts: 1},
         # The induction sleep pass, nightly: one bounded consolidation over
         # the recorded corpora (the hit ledger and the settled gate calls),
         # seeded from the date, filing ADR 0079 proposals and nothing more.
         # A tenant-less tick fans out to `:induction_sleep_tenants`.
         {"37 3 * * *", AshEnterprise.Induction.SleepWorker, queue: :induction, max_attempts: 1},
         # Better match rules from what stewards decided, filed as a proposal
         # for a person (ADR 0047). One job per tenant with active rules.
         {"52 3 * * *", AshEnterprise.Mdm.LearnMatchRulesWorker,
          queue: :induction, max_attempts: 3},
         # One sync step per active linked account per vertical. The
         # scheduler only enqueues; each vertical's worker is unique per linked
         # account, so a tick that lands while a step is still queued, running
         # or snoozed through a long backfill collapses into it.
         {"*/10 * * * *", AshEnterprise.Integration.SyncScheduler,
          args: %{"integration" => "google-calendar"}},
         {"*/5 * * * *", AshEnterprise.Integration.SyncScheduler,
          args: %{"integration" => "google-mail"}},
         {"*/5 * * * *", AshEnterprise.Integration.SyncScheduler,
          args: %{"integration" => "slack"}},
         # The morning brief: every fifteen minutes in UTC, a no-op until
         # `:morning_brief_compose_at` (below) on the display zone's clock, then
         # one compose per calendar owner per local day. A tick, not a 06:30
         # entry, because the zone is runtime config and the day must survive
         # DST and a node that was down at 06:30 — see the scheduler's moduledoc.
         {"*/15 * * * *", AshEnterprise.Agents.MorningBriefScheduler},
         # PROD-17: lineage past its 14-day window is deleted daily
         # (AshEnterprise.Lineage.Retention).
         {"17 4 * * *", AshEnterprise.Lineage.PruneWorker},
         # ADR 0024's age half: every audit chain is verified daily and the result stored as
         # evidence for the criteria it evidences (AshEnterprise.Audit.ChainVerifyWorker);
         # then events and evidence past the ninety-day hot window move to the archive
         # store, verified before any hot row is deleted (AshEnterprise.Audit.Retention).
         {"5 3 * * *", AshEnterprise.Audit.ChainVerifyWorker},
         # CC8.1's other half: the forge's own review-before-merge settings read daily and
         # recorded as evidence (AshEnterprise.Compliance.RepositorySettingsWorker); a
         # no-op until a deployment enables it and names its repositories.
         {"35 3 * * *", AshEnterprise.Compliance.RepositorySettingsWorker},
         {"40 3 * * *", AshEnterprise.Audit.RetentionWorker},
         # Committed audit events to the deployment's OTLP log endpoint, each chain from its
         # own cursor (AshEnterprise.Audit.ExportWorker). Without an endpoint (config/runtime.exs)
         # a run does nothing and says so in its result.
         {"* * * * *", AshEnterprise.Audit.ExportWorker},
         # `ash_compliance`'s freshness sweep, hourly, for every organization: stale or
         # missing evidence becomes an `:unknown` finding.
         {"15 * * * *", AshEnterprise.Compliance.FreshnessSweepWorker},
         # A scheduled control's review falls due once a period: the worker records one
         # occurrence per organization with a published recipe, template and period, and the
         # soc2 pack's recipes open the review (AshEnterprise.Compliance.ScheduledReviewWorker).
         {"25 5 * * *", AshEnterprise.Compliance.ScheduledReviewWorker},
         # ADR 0098: each organization's active forecast specs get one run a week, at Monday's
         # cutoff, and each run its review when its window has closed. Daily, so a missed day
         # is made up with the same cutoff (AshEnterprise.Forecast.Schedule).
         {"50 4 * * *", AshEnterprise.Forecast.ScheduleWorker},
         # Signers a request is waiting on hear again once the host's interval passes with no
         # word (AshEnterprise.Signatures.ReminderWorker: seven days unless `interval_days` is set).
         {"45 5 * * *", AshEnterprise.Signatures.ReminderWorker},
         # PROD-18: commitments in sent mail and Slack, and follow-ups to ended
         # meetings, proposed as action items (AshEnterprise.Canonical.Commitments).
         # Messages are read only by the in-zone model; with none, they wait.
         {"*/10 * * * *", AshEnterprise.Canonical.Commitments.SweepWorker},
         # ADR 0062: planning runs whose solver session is gone (lease expired, no outcome) end
         # `:unknown` / `:lease_lost` -- or `:cancelled` when a cancel is on record.
         {"* * * * *", AshEnterprise.Planning.LeaseSweeper, queue: :planning, max_attempts: 1}
       ] ++ standing_crontab}
  ]

# --- The process engine's three host callbacks --------------------------------
#
# `ash_bpmn` deliberately knows nothing about what an action is, who a manager is, or what a
# decision is. Each is a module here, and each is the seam that keeps business logic out of
# the process graph: a rule expressed in a diagram is a rule every non-process caller
# bypasses.
config :ash_bpmn,
  ash_domains: [AshEnterprise.Bpmn],
  assignment_resolver: AshEnterprise.Process.AssignmentResolver,
  action_invoker: AshEnterprise.Process.ActionInvoker,
  decision_resolver: AshEnterprise.Process.DecisionResolver,
  # Without this the engine reads an instance's definition in the instance's own tenant, which
  # cannot see a platform baseline -- and the failure is silent: the token claims and the
  # process sits at its start node forever.
  definition_loader: AshEnterprise.Process.DefinitionLoader,
  # The trigger engine's adapter over the audit log. Every coupling to the log lives there:
  # the streaming cursor protocol, the published event-context contract, the per-chain
  # ordering declaration, and the publish-time audited? check.
  event_source: AshEnterprise.Audit.EventSource,
  # The sweep fans out to one job per tenant, every minute (the crontab above). Enumerated
  # from the data, the same way the prototype's cron sweep did it: every tenant with a
  # published, enabled subscription. Evaluated per call; see
  # `AshEnterprise.Bpmn.Subscription.trigger_tenants/0`.
  trigger_tenants: {AshEnterprise.Bpmn.Subscription, :trigger_tenants, []},
  # How the people a task's timer names are told: a reminder, an escalation that added
  # people, an expiry. Without it, a draft with a reminder or an escalation is refused at
  # publish (ash_bpmn DESIGN.md §11.8). `AshEnterprise.Process.TaskNotices`.
  task_notifier: AshEnterprise.Process.TaskNotices,
  # A transaction of the engine's takes the tenant's audit lock before it locks a row, as every
  # audited write does (`AshEnterprise.Audit.LockOrder`).
  host_lock: {AshEnterprise.Audit.LockOrder, :audit_lock!, []},
  # Token movement is broadcast here after each step commits
  # (`AshBpmn.FlightView`): the flight views listen, and refresh their markers
  # by reading again as the viewer. A broadcast carries ids and statuses only.
  pubsub_server: AshEnterprise.PubSub

# The one recipe that may run as the person whose write caused its event: an access
# request's writer is the person asking. Exactly one key; a list of any other length refuses
# every key (`AshEnterprise.Bpmn.Subscription.Authority`).
config :ash_enterprise, AshEnterprise.Bpmn.Subscription,
  causing_person_keys: ["access_request.submitted"]

# Who gets a task whose candidates, minus its exclusions, leave nobody (a tenant's only
# administrator granting a role their own review excludes them from). Resolved in the task's
# tenant like a diagram's clauses, and still minus the exclusions; a finding records every
# such task (`AshEnterprise.Process.AssignmentResolver.no_eligible_candidate/2`).
config :ash_enterprise, AshEnterprise.Process.AssignmentResolver,
  no_eligible_candidate: [%{"kind" => "role", "of" => "Platform Operator"}]

config :ash_decisions,
  ash_domains: [AshEnterprise.Decisions],
  # Discarding a draft locks its row; the audit lock comes first, as for `ash_bpmn` above.
  host_lock: {AshEnterprise.Audit.LockOrder, :audit_lock!, []}

# The paper clause tables' publish gate: a `paper.clause.*` table publishes
# only when it is UNIQUE, answers a single boolean `include`, gives every rule
# a reason, and verifies complete (`AshEnterprise.Documents.Paper.
# ClauseTableVerifier`). Every other key is untouched.
config :ash_decisions,
  publish_verifiers: [AshEnterprise.Documents.Paper.ClauseTableVerifier]

# The paper kernel's lock inputs: `mix paper.lock` hashes these and writes
# `priv/paper.lock.json`; `mix paper.lock --check` fails when a schema or the
# layout drifts without a version bump. The modules are the host's own — see
# `AshEnterprise.Documents.Paper`.
config :ash_paper,
  schemas: [
    AshEnterprise.Credentialing.Paper.CredentialStatusLetter.Schema,
    AshJourneys.Manual.Paper.Schema
  ],
  layouts: [AshEnterprise.Documents.Paper.Letter, AshJourneys.Manual.Paper.Layout]

# The document kinds this host issues (`AshEnterprise.Documents.Paper.Kind`):
# the paper machinery names no business domain; each kind is a module the
# host lists here. The host kinds live with the code they read.
config :ash_enterprise, AshEnterprise.Documents.Paper,
  kinds: [AshEnterprise.Credentialing.Paper.CredentialStatusLetter]

# --- The compliance plane (ADR 0035) -------------------------------------------
#
# `ash_compliance` resolves the repo and table prefix through application env,
# the same pattern `ash_compliance`'s own resources use and the one
# `ash_events_projections` (the projector engine it rides on) demands here: a
# library that must not fork its resources per host reads its wiring from the
# host's config. The `ash_compliance_` prefix keeps the fourteen control-plane
# and data-plane tables namespaced beside `bpmn_*` and `ash_projection_*`.
config :ash_compliance,
  repo: AshEnterprise.Repo,
  table_prefix: "ash_compliance_",
  # Where evidence older than the hot window lives (`AshEnterprise.Audit.Retention`).
  # Every read of evidence for a period (the freshness sweep, the audit package) takes
  # the hot table and this archive together.
  evidence_archive: AshEnterprise.Audit.ArchivedEvidence,
  # Whose rows an actor reads. The resources carry an `organization_id` and no
  # multitenancy (a catalog or rule set may be every organization's), so without this a
  # plain read returns every organization's rows.
  read_scope: AshEnterprise.Compliance.ReadScope,
  # And whose rows an actor writes: their own organization's, never another's or a shared one.
  # Seeds, projectors and workers write with `authorize?: false`.
  write_scope: AshEnterprise.Compliance.ReadScope,
  # Who wrote a rule set, and that somebody else puts it into force, whoever calls
  # `activate` and however. Seeds name their system actor.
  authorship: AshEnterprise.Compliance.Authorship

# The projector engine: one config for the repo it drains against, the PubSub
# server wake-ups broadcast on, the event log it scans, and the projectors it
# boots. `event_table` names the log table the drain SELECTs — the compliance
# log, not the central audit log (`AshEnterprise.Compliance.EventLog` exists
# precisely because the two are different contracts; see its moduledoc).
config :ash_events_projections,
  repo: AshEnterprise.Repo,
  pubsub: AshEnterprise.PubSub,
  event_log: AshEnterprise.Compliance.EventLog,
  event_table: "compliance_events",
  projectors: [
    AshEnterprise.Compliance.Projector,
    AshEnterprise.Mdm.QualityProjector,
    AshEnterprise.Compliance.PolicyAcknowledgementProjector
  ],
  start_projectors?: true,
  start_probe?: true

# The strangler ledger's wake. The `pg_notify` the ledger trigger emits is
# routed here by `AshStrangler.Listener`; the worker's own cron entry in the
# Oban config above is the sweep that guarantees a missed wake costs delay,
# not delivery.
# ADR 0032: `mix ash_greenmask.gen.config` reads this app's `ash_domains`. Strict: a
# stored resource with a `sensitive?` attribute and no `greenmask` block refuses
# generation. The `config` layout is the `dump` section greenmask reads, with the
# excluded tables and `no-blobs`; scripts/greenmask-drill supplies the rest. A resource
# whose postgres block names no schema is in the repo's default, `public`.
config :ash_greenmask, strict?: true, layout: :config, default_schema: "public"

config :ash_strangler, ledger_drain: {AshEnterprise.Ledger.UserDrainWorker, :nudge}

# ADR 0012: the lineage runId IS the audit correlation id, so
# "lineage for this audit entry" is a lookup rather than a join across
# vocabularies. The host transport (`AshEnterprise.Lineage.Transport`) keeps
# every event in the lineage store (the Lineage app), and also posts it to an
# OpenLineage backend once `:http_base_url` is set, e.g. for the local Marquez:
#   config :ash_open_lineage, http_base_url: "http://localhost:5000"
config :ash_open_lineage,
  correlation_provider: AshEnterprise.Platform.Correlation,
  transport: AshEnterprise.Lineage.Transport

# The lineage store buffers events off the writer's path and writes them once
# a second (`AshEnterprise.Lineage.Store`); retention deletes after 14 days
# (`AshEnterprise.Lineage.Retention`).
config :ash_enterprise, AshEnterprise.Lineage.Store,
  mode: :buffered,
  flush_interval_ms: 1_000,
  max_batch: 500,
  max_buffer: 20_000

config :ash_enterprise, AshEnterprise.Lineage.Retention, days: 14

# The agent runs' OpenLineage events (`AshAgent.OpenLineage`, off by default there
# too): on, every agent run — delegated child runs included — reaches the lineage
# store, the Mermaid view and the Cytoscape DAG through
# `AshEnterprise.Lineage.AgentEmitter`.
agent_open_lineage = Application.get_env(:ash_enterprise, :agent_open_lineage, false)
config :ash_enterprise, :agent_open_lineage, agent_open_lineage

if agent_open_lineage do
  config :ash_agent, :open_lineage, AshEnterprise.Lineage.AgentEmitter
  # The mission run facet: the emitter answers the criteria lock a run under a
  # mission bound (the package merges it under `run.facets`).
  config :ash_agent, :open_lineage_run_facets, AshEnterprise.Lineage.AgentEmitter
end

# Evidence retention (ADR 0024, `AshEnterprise.Audit.Retention`): audit events and evidence
# artifacts stay hot for 90 days, then move to the archive tables after the copy verifies.
# `purge_after_days: nil` keeps the archive for ever; a deployment that purges sets a number,
# and anything under 400 is refused (the archive's triggers refuse younger rows anyway).
# A run moves up to `max_batches` batches of `batch_size` events from each chain, and no
# further batch once `deadline_ms` has passed; what is left is reported and taken next run.
config :ash_enterprise, AshEnterprise.Audit.Retention,
  hot_days: 90,
  purge_after_days: nil,
  batch_size: 10_000,
  max_batches: 10,
  deadline_ms: 600_000

# The freshness sweep's inputs (`AshEnterprise.Compliance.FreshnessSweepWorker`).
config :ash_enterprise, AshEnterprise.Compliance.FreshnessSweepWorker,
  controls_file: "docs/controls.json",
  categories: [:security, :availability]

# CC8.1's repository-settings sweep (`AshEnterprise.Compliance.RepositorySettingsWorker`),
# daily: a no-op until a deployment enables it and names its repositories. Evidence is
# recorded through `AshCompliance.Evidence.Runner` over the package producer
# (`AshCompliance.Evidence.Producers.GithubBranchProtection`);
# `min_approvals`/`compensating_control` are the producer's config. The forge's token is
# `EVIDENCE_GITHUB_TOKEN` (`config/runtime.exs`), never compiled in.
config :ash_enterprise, AshEnterprise.Compliance.RepositorySettingsWorker,
  enabled: false,
  repositories: [],
  min_approvals: 1

# Event replay clears only the resources named here, and only where `allow?` is true
# (`AshEnterprise.Audit.ClearRecordsForReplay`). Off here, so production refuses; dev and
# test turn it on.
config :ash_enterprise, AshEnterprise.Audit.ClearRecordsForReplay,
  allow?: false,
  resources: []

# The ACP wire adapter's host seams (`AshEnterprise.Acp`): its session store is
# in memory, so a restart empties it.
# The operator's wall clock for the daily-loop surfaces (Today, Calendar,
# People): which zone "today" is cut in and times are printed in. Stored data
# stays UTC. `DISPLAY_TIME_ZONE` overrides it at boot (config/runtime.exs).
config :ash_enterprise, :display_time_zone, "America/Toronto"

# When the daily morning brief is composed, on that clock
# (`AshEnterprise.Agents.MorningBriefScheduler`).
config :ash_enterprise, :morning_brief_compose_at, ~T[06:30:00]

# Clarity content providers this application contributes. ash_strangler ships
# its mapping diagram (legacy relation -> resource, column by column) as a
# provider but does not register it, because a package cannot know whether
# the host wants it; this host does, so the "Strangler Mapping" tab appears on
# strangled resources and their domain in /clarity.
config :ash_enterprise, :clarity_content_providers, [
  AshStrangler.ClarityContent.MappingDiagram
]

config :ash_acp,
  session_store: AshEnterprise.Acp.SessionStore,
  prompt_target: AshEnterprise.Acp.SessionStore,
  permission_request: AshEnterprise.Acp.Approvals,
  surface_provider: AshEnterprise.Acp.Surfaces,
  # The `ash` extension methods: list surfaces, open one directly (a record
  # selected, no model turn), act on it as the session actor.
  ext_methods: AshEnterprise.Acp.ExtMethods,
  # The command palette (`available_commands_update`), derived from the
  # surface registry each time a palette is built, so every transport —
  # `mix ash_acp.stdio` included — sends the same one. ash_acp prunes it per
  # actor with `Ash.can?/3` against the action each command runs.
  candidate_actions: {AshEnterprise.Surfaces, :candidate_actions, []},
  # No "allow always": a permission request is an invocation's approval
  # (`AshEnterprise.Acp.Approvals`), and there is no standing grant to record.
  permission_options: [:allow_once, :reject_once],
  # The tool kind of every call, from the action's `AshAgent.Effects`
  # declaration (`AshEnterprise.Acp.kind/2`), so a spec need not name it.
  kind_resolver: AshEnterprise.Acp,
  agent_info: %{name: "ash_enterprise", version: "0.1.0"}

# The trigger sweep dispatches each event inside its own transaction -- deliberately, so a
# dispatch row and the instance it records are committed together and a crashed sweep replays
# cleanly. Ash cannot send notifications from inside a transaction, so the writes the engine
# makes there produce "missed notification" warnings by design rather than by mistake.
#
# Ignored rather than raised: the notifications in question are PubSub updates for engine
# bookkeeping, and nothing subscribes to them. A *host* write that needed its notification
# would not be happening inside the sweep.
config :ash, :missed_notifications, :ignore

# How `min_length` / `max_length` / `string_length` count a string. Ash 3.33
# requires the choice to be explicit rather than inherited, because the two
# answers disagree about what a length *is*.
#
# `:codepoints` is what SQL counts, so an attribute validated in Elixir and the
# same attribute checked by Postgres agree -- and `max_length` genuinely bounds
# how much gets stored. Under `:mixed` (the old behaviour) Elixir counts
# graphemes while atomic updates defer to the data layer, and since one grapheme
# can carry an unbounded run of combining characters, `max_length` stops being a
# size bound at all. An application that treats its database as the record of
# truth cannot have its own validation disagree with it, so: codepoints.
config :ash, default_string_length_count: :codepoints

# Third-party changes verified temporal safe (Ash reads this at compile time).
# On a temporal resource ash_events' replay wrapper is only as safe as the change
# it wraps, and these declare nothing themselves:
#
#   * AshCloak.Changes.Encrypt encrypts an argument into its `encrypted_` column
#     through the vault. It reads no clock and its result does not depend on
#     when the write is "as of" (CalendarEvent's location).
config :ash, :temporal_safe_modules, [AshCloak.Changes.Encrypt]

config :ash_graphql, authorize_update_destroy_with_error?: true

config :mime,
  extensions: %{"json" => "application/vnd.api+json"},
  types: %{"application/vnd.api+json" => ["json"]}

config :ash_json_api,
  show_public_calculations_when_loaded?: false,
  authorize_update_destroy_with_error?: true

# These enable behaviors that will become the default in the next major
# version of Ash. Setting them now opts your application into the new
# behavior and ensures a seamless upgrade. See the backwards compatibility
# guide for an explanation of each setting:
# https://hexdocs.pm/ash/backwards-compatibility-config.html
config :ash,
  allow_forbidden_field_for_relationships_by_default: true,
  include_embedded_source_by_default?: false,
  show_keysets_for_all_actions?: false,
  default_page_type: :keyset,
  policies: [no_filter_static_forbidden_reads?: false],
  keep_read_action_loads_when_loading?: false,
  default_actions_require_atomic?: true,
  read_action_after_action_hooks_in_order?: true,
  bulk_actions_default_to_errors?: true,
  transaction_rollback_on_error?: true,
  redact_sensitive_values_in_errors?: true,
  many_to_many_destroy_destination_on_match?: true,
  known_types: [AshPostgres.Timestamptz, AshPostgres.TimestamptzUsec, AshMoney.Types.Money],
  custom_types: [money: AshMoney.Types.Money]

config :spark,
  formatter: [
    remove_parens?: true,
    "Ash.Resource": [
      section_order: [
        :rate_limit,
        :graphql,
        :json_api,
        :admin,
        :authentication,
        :token,
        :user_identity,
        :postgres,
        :resource,
        :code_interface,
        :actions,
        :policies,
        :pub_sub,
        :preparations,
        :changes,
        :validations,
        :multitenancy,
        :attributes,
        :relationships,
        :calculations,
        :aggregates,
        :identities
      ]
    ],
    "Ash.Domain": [
      section_order: [
        :graphql,
        :json_api,
        :admin,
        :resources,
        :policies,
        :authorization,
        :domain,
        :execution
      ]
    ]
  ]

# --- Observability -----------------------------------------------------------
#
# OpentelemetryAsh implements Ash.Tracer, so every action, query, changeset,
# validation, change and calculation becomes a span with no per-resource wiring.
# That is the same "declare once, derive everywhere" property as the rest of the
# platform: a new resource is instrumented by virtue of being a resource.
#
# Note the honest limitation recorded in
# docs/manifesto/07-what-we-do-not-have.md: opentelemetry_ash is 0.1.x and thin
# relative to what enterprise APM expects. Expect to extend it.
config :ash, :tracer, [AshEnterprise.Telemetry.AshTracer]

# Traces go nowhere unless an OTLP endpoint is configured, which is the right
# default for a template: exporting by accident is worse than not exporting.
# Set OTEL_EXPORTER_OTLP_ENDPOINT to turn it on (see config/runtime.exs).
# Exporters are named per processor: never set the global `span_processor` or
# `traces_exporter` keys (see AshEnterprise.Telemetry).
config :opentelemetry,
  processors: [{AshEnterprise.Telemetry.SpanProcessor, %{}}]

# Teach Postgrex about the pgvector wire type. See lib/ash_enterprise/postgrex_types.ex.
config :ash_enterprise, AshEnterprise.Repo, types: AshEnterprise.PostgrexTypes

# The evidence substrate's repo (AST-152): package-owned module, host-owned
# credentials and database (residency is the host's concern — ADR 0042).
# The migrations stay the package's: a host's config files are the only ones
# evaluated, so this host pins the package's own versioned migration set
# (`priv/repo`: the package tables only, since ash_evidence#10; its test host's
# tables stay in `priv/test_repo` and are not used here; ecto resolves the path
# against the dep's app dir), and the shared database tracks them under their
# own timestamps, which #10 kept. The repo is in
# `:ecto_repos` above, so it migrates together with the host's own. The
# pgvector encode/decode rides the package's PostgrexTypes — this host's own
# types module is separate.
config :ash_evidence, AshEvidence.Repo, priv: "priv/repo"

# The MDM match family earns the band table the matcher already bands through
# (`AshEnterprise.Mdm.Banding`), not a `judgments_band_<family>` one.
config :ash_enterprise, :band_table_keys, %{"mdm_matches" => "mdm:match_bands"}

# The model's second opinion on review-banded match pairs (S1-83,
# `AshEnterprise.Mdm.SecondOpinion`): off until a deployment has an in-zone
# instrument and turns it on. Until its band table is certified it only shows
# beside the pair and decides nothing.
config :ash_enterprise, AshEnterprise.Mdm.SecondOpinion, enabled: false

# The processes an agent may start through the `start_process` tool
# (`AshEnterprise.Process.StartableKey`). None until a deployment names one.
config :ash_enterprise, :agent_startable_processes, []

# What the lowest range of an earned band table does
# (`AshJudgments.Calibration.FamilyConfig`, `low_band`). It takes effect only
# when calibration also earned a lower threshold; until then a table has two
# ranges, admit and review.
#
# - The code standards, and the agent-reply style questions asked of an
#   assistant's answers, admit a confident no: the fact is `false`, admitted
#   without review, like a confident yes is admitted as `true`.
# - MDM drops a confidently different pair (omit): there is no golden record
#   to merge it into, and no fact to write.
config :ash_judgments, :families, %{
  commenting: %{low_band: :admit_no},
  house_style: %{low_band: :admit_no},
  model_call_location: %{low_band: :admit_no},
  query_strategy: %{low_band: :admit_no},
  agent_reply_style: %{low_band: :admit_no},
  # The pre-flight gate's System One questions (AST-79): a confident no is
  # what lets the gate's banding table allow a deferred call.
  agent_gate_destructive: %{low_band: :admit_no},
  agent_gate_scope: %{low_band: :admit_no},
  mdm_matches: %{low_band: :omit}
}

# The verdicts surface opens the sealed text a model judged, and reads the
# thresholds of the band-table version that banded it, through this host
# (`AshJudgments.Banding.ReviewSource`).
config :ash_judgments, :review_source, AshEnterprise.SystemOne.ReviewSource

# MDM mapping targets: the host's golden-resource allowlist. A Mapping row
# may only target what is declared here — fail closed (ADR 0054).
# The host's actor context (ADR 0087): what the platform base's checks build a context
# with for an actor that arrives without one.
config :ash_platform, actor_context: AshEnterprise.Security.ActorContext

config :ash_mdm, :allowed_targets, %{
  "AshEnterprise.Canonical.Person" => AshEnterprise.Canonical.Person,
  "AshEnterprise.Canonical.Account" => AshEnterprise.Canonical.Account
}

# MDM-8: the default LLM proposer — one structured ReqLLM call over the
# proposal manifest, resolved through the same profile machinery as every
# instrument call. Tests inject a fake MFA instead.
config :ash_enterprise, :mdm_proposal_llm, {AshEnterprise.Mdm.LlmProposer, :generate, []}

# The MDM bulk import (`AshEnterprise.Mdm.BulkImport`, docs/runbooks/bulk-import.md).
# `max_rows` refuses a larger file before anything lands; `max_file_size` is the
# upload limit in bytes (50,000 rows of about ten short columns fit in 30 MB);
# rows land `chunk_size` at a time, in slices of `slice_ms` with the job snoozed
# between them, so no execution outlives Oban's Lifeline `rescue_after` above.
# `upload_dir` holds an upload between the wizard and the batch worker, and
# defaults to a directory under the system temp dir. A row whose
# `residency_column` value names a residency the landing region does not admit
# is refused and reported, never landed.
config :ash_enterprise, AshEnterprise.Mdm.BulkImport,
  max_rows: 50_000,
  max_file_size: 30_000_000,
  chunk_size: 1_000,
  slice_ms: 60_000,
  residency_column: "residency"

config :ash_enterprise,
  ecto_repos: [AshEnterprise.Repo, AshEvidence.Repo],
  generators: [timestamp_type: :utc_datetime],
  ash_domains: [
    AshEnterprise.Legacy,
    AshEnterprise.Legacy.Twins,
    AshEnterprise.Accounts,
    AshEnterprise.Security,
    AshEnterprise.Audit,
    AshEnterprise.Reference,
    AshEnterprise.Bpmn,
    AshEnterprise.Forecast,
    AshEnterprise.Decisions,
    AshEnterprise.Process,
    AshEnterprise.Compliance,
    AshEnterprise.LegacyAgent,
    AshEnterprise.SystemOne,
    AshEnterprise.Erasure,
    AshEnterprise.Ingestion,
    AshEnterprise.Canonical,
    AshEnterprise.BusinessEvents,
    AshEnterprise.Integration,
    AshEnterprise.Agents,
    AshEnterprise.Execution,
    AshEnterprise.Provenance,
    AshEnterprise.AI,
    AshEnterprise.Assistant,
    AshEnterprise.Attention,
    AshEnterprise.Explore,
    AshEnterprise.Mdm,
    AshEnterprise.Lineage,
    AshEnterprise.Licences,
    AshEnterprise.Credentialing,
    AshEnterprise.Automation,
    AshEnterprise.Quality,
    AshEnterprise.Planning,
    AshEnterprise.Documents,
    AshEnterprise.Flags,
    AshEnterprise.Exports,
    AshEnterprise.Signatures
  ],
  base_resources: [AshEnterprise.Platform.Resource]

# ADR 0072: the feature flags this build declares, key => what it turns on. A tenant
# decides who sees each one with an `AshEnterprise.Flags.Flag` row; an undeclared key
# is off everywhere. `FLAGS_OFF` (config/runtime.exs) kills declared keys.
config :ash_enterprise, AshEnterprise.Flags.Catalogue,
  flags: %{
    "ont_model_map" =>
      "The model map at /app/ontology: the generated overlay of the model — every type, its actions and where its rows come from (ADR 0081). Offered to the Builder recipe's holders only.",
    "ont_why" =>
      "Where a value came from: the Why page and the assistant's explain tool for a value's address (ADR 0078).",
    "ont_steward_why" =>
      "The steward's Why: a button beside a golden record's name and email, and a match's score, that opens where the value came from (ADR 0078). Needs ont_why.",
    "ont_explore" =>
      "Explore at /app/explore: the types a person may read, and the records of each, found by the fields they may see.",
    "ont_record_page" =>
      "The record page at /app/r/<type>/<id>: one page for one record of any type a person may read. Off, the address opens the record on its own surface.",
    "ont_proposals" =>
      "The proposals on /app/approvals: what waits for a person's decision across the places that hold proposals, as one list to read. Each is decided on its own page.",
    "ont_missions" =>
      "The missions at /app/missions: the agent work a person may read, where each stands, what its criteria came to and what waits for a person. To read only."
  }

# ADR 0026 as amended: a model outside the zone is a sub-processor, called only for a
# tenant that has recorded an opt-in (`AshEnterprise.AI.Models.check/3`). A call that
# names no tenant is refused there unless its caller is listed here, which a caller
# earns by sending no tenant's data at all. The catalogue translator sends only this
# repository's own strings.
config :ash_enterprise, AshEnterprise.AI.Models, tenantless_callers: ["l10n.translate"]

# ADR 0051: the business-event ledger. `region` partitions its chain, lock and
# feed; `residency_tag` is what every row declares. Runtime overrides both from
# BUSINESS_EVENTS_REGION / CANONICAL_ZONE (config/runtime.exs).
config :ash_enterprise, AshEnterprise.BusinessEvents,
  region: :local,
  residency_tag: "local",
  emit?: true

# Every record a provider sync fetches lands sealed under the erasure
# scope of the linked account it came through (ADR 0024). Leaving `:lander`
# unset falls back to `Landing.NotWired`, which refuses every landing (and so
# every sync) rather than land content outside a scope.
config :ash_enterprise, AshEnterprise.Integration.Landing,
  lander: AshEnterprise.Integration.Landing.Scoped

# The OMP bridge's boot sweep fails :running runs whose session process is
# gone (orphans of a BEAM restart). Default on. The registry it checks is
# LOCAL — where several BEAMs share one database (e.g. a two-VM live gate),
# set this false on every instance but one, or the first boot will fail the
# other instance's live runs. See AshEnterprise.Agents.OmpSession.
config :ash_enterprise, :agents, sweep_orphans_on_boot?: true

# Planning runtime (ADR 0062). `planning_memory_bytes` / `planning_cpu_seconds` are the ceilings a
# model version's declared limits are refused above (the `prlimit --as` cap is the declared
# memory, never more). `planning_model_dir` holds `<key>/<key>.mzn`, `<key>.mzc.mzn` and
# `validator.ex` per model: set per deployment (`PLANNING_MODEL_DIR` in config/runtime.exs), nil
# means no model can run. The `:planning` keyword is the session runtime:
#
#   * `max_heavy_sessions` -- live solver sessions allowed at once (a heavy solve is one OS
#     process tree under `prlimit`);
#   * `lease_ms` / `poll_ms` -- run lease length, and how often a session renews it and checks
#     for a recorded cancel;
#   * `backends` -- the allow-list a model version's `backend_profile["backend"]` is looked up
#     in (a profile never reaches `String.to_atom/1`);
#   * `sweep_orphans_on_boot?` -- like the OMP bridge's: the registry it checks is local, so
#     leave it on only for the node that owns the solver.
config :ash_enterprise,
  planning_memory_bytes: 2_000_000_000,
  planning_cpu_seconds: 900

config :ash_enterprise, :planning,
  max_heavy_sessions: 1,
  lease_ms: 300_000,
  poll_ms: 2_000,
  backends: %{"solverl" => AshPlanning.Backend.Solverl},
  sweep_orphans_on_boot?: true

# The resources with rows of a world (ADR 0080, `AshEnterprise.Worlds`), each with its path
# of relationships to the planning run whose `scenario_ref` names it. In a world every other
# resource is refused, never read live. Before adding one, read its calculations, aggregates and
# read filters: they are not narrowed, and one over live rows is a live figure in a what-if.
config :ash_enterprise, :world_resources, [
  {AshEnterprise.Planning.Run, []},
  {AshEnterprise.Planning.Candidate, [:run]},
  {AshEnterprise.Planning.CheckResult, [:candidate, :run]}
]

# The adjudication orchestrator's plumbing knobs (AST-152). Two numbers, and
# neither is a threshold in the law-4 sense: nothing here decides what is
# admitted — bands stay versioned DMN band tables, the assertion records what
# the aggregation composed. These bound the TRANSPORT and the RETRIEVAL
# budget:
#
#   * `max_questions_per_call` — how many runtime questions ride ONE
#     instrument request (the profile cap, AC-5). Candidates beyond the cap
#     are chunked into further calls; nothing is ever dropped. Pure transport
#     plumbing, like an Oban concurrency.
#   * `max_expansion_steps` — the proof-growth budget: how many times an
#     insufficient aggregate may re-retrieve before the packet is closed with
#     `requires_expansion: true` and the thinness is reported, never hidden.
#     Retrieval economics, not admission policy — the disposition that comes
#     out is whatever the evidence says.
# The declared subject resources whose registry questions are queryable
# predicates of the facts surface (S1-65): the filter vocabulary derives from
# THESE declarations. The showcase's search beat declares its own.
config :ash_enterprise, :system_one_subject_resources, [
  AshEnterprise.SystemOne.ShowcaseSubject
]

config :ash_enterprise, :system_one_evidence,
  max_questions_per_call: 5,
  max_expansion_steps: 1

# Configure the endpoint
config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: AshEnterpriseWeb.ErrorHTML, json: AshEnterpriseWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: AshEnterprise.PubSub

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :ash_enterprise, AshEnterprise.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  ash_enterprise: [
    # bpmn-js ships an icon font and its stylesheet references the files by relative path.
    # Without loaders esbuild fails outright on the unresolved `.woff` -- it is not a
    # cosmetic gap, the build stops. Inlined as data URLs, which `font-src 'self' data:`
    # in the CSP already permits, so the diagram palette renders without widening it.
    #
    # Two entry points. Mermaid (several megabytes) is its own bundle, loaded the first time a
    # live diagram appears (`loadMermaid` in app.js), never part of app.js. Named entries
    # (`out=in`) keep both files directly under `assets/js/` even though the second lives in
    # deps/. `/assets/*` stays external so app.js's `import("/assets/js/...")` is left for the
    # browser to resolve. The chart engine (`ash_a2ui_chart`, Observable Plot, ISC) is a third:
    # the host owns the npm dependency, and `loadChart` in app.js imports it the first time a
    # `:chart` component appears on a surface.
    args:
      ~w(app=js/app.js ash_a2ui_mermaid=../deps/ash_a2ui/priv/js/ash_a2ui_mermaid.js
         ash_a2ui_chart=../deps/ash_a2ui/priv/js/ash_a2ui_chart.js
         --bundle --target=es2022 --outdir=../priv/static/assets/js
         --external:/fonts/* --external:/images/* --external:/assets/* --alias:@=.) ++
        ~w(--loader:.woff=dataurl --loader:.woff2=dataurl --loader:.ttf=dataurl
           --loader:.eot=dataurl --loader:.svg=dataurl),
    cd: Path.expand("../assets", __DIR__),
    env: %{
      "NODE_PATH" => [
        Path.expand("../deps", __DIR__),
        Mix.Project.build_path(),
        # The ash_bpmn hook lives in `deps/ash_bpmn/priv/js/` and imports `bpmn-js`, which is
        # installed here. Node resolution walks up from the *importing file*, so without this
        # it searches `deps/ash_bpmn/node_modules` and upwards and never reaches the assets
        # directory -- the build fails outright rather than degrading.
        Path.expand("../assets/node_modules", __DIR__)
      ]
    }
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  ash_enterprise: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{
      "NODE_PATH" => [
        Path.expand("../deps", __DIR__),
        Mix.Project.build_path(),
        # The ash_bpmn hook lives in `deps/ash_bpmn/priv/js/` and imports `bpmn-js`, which is
        # installed here. Node resolution walks up from the *importing file*, so without this
        # it searches `deps/ash_bpmn/node_modules` and upwards and never reaches the assets
        # directory -- the build fails outright rather than degrading.
        Path.expand("../assets/node_modules", __DIR__)
      ]
    }
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  # `linked_account_id` / `channel_id`: the Slack sync's structural log
  # metadata (ids only, never content).
  metadata: [:request_id, :linked_account_id, :channel_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# A2UI experience layer: task modes (create/view/edit), conditional
# pagination, typed feedback, and the semantic admin catalog. The experience
# layer is ash_a2ui's only composition (v1 and its `experience_version` key
# were removed upstream), so the catalog is the one choice left: `:admin_v1`,
# app-wide -- every surface is `AshA2ui.Standalone`-based, so nothing
# per-surface is needed. See docs/adr/0033-experience-layer-adoption.md.
config :ash_a2ui, catalog: :admin_v1

# What a `?world=<ref>` in an address names (ADR 0080).
config :ash_a2ui, :world_provider, AshEnterprise.Worlds

# The renderer reads and writes in tasks (ADR 0058 of ash_a2ui). A task does not inherit the trace
# context, the correlation id or the actor of the event that started it; each is bound into it here,
# so a read behind a surface stays a child of the event that asked for it.
config :ash_a2ui, task_wrapper: {AshEnterprise.Telemetry.TaskContext, :bind}

# The modules that declare journeys (`AshJourneys`), for its tasks: `mix
# ash_journeys.lock --check` and `mix ash_journeys.gettext.extract
# --check-up-to-date` in `check`, `approve`, `impact` and `export`; and for
# `journey:` references in docs/controls.json.
config :ash_journeys,
  journeys: [
    AshEnterprise.Journeys.Offboarding,
    AshEnterprise.Journeys.Teams,
    AshEnterprise.Journeys.OffboardingAcceptance,
    AshEnterprise.Journeys.StewardReview
  ]

# This application's own acceptance criteria (`ash_acceptance`), in the journeys'
# vocabulary: `mix ash_acceptance.plan --check`, `mix ash_acceptance.lock --check` and
# `mix ash_acceptance.export --sdlc --check` sit in `check` and CI, and the certify
# workflow compiles them (`mix ash_enterprise.certify.compile`).
config :ash_acceptance,
  specs: [AshEnterprise.Acceptance.Offboarding, AshEnterprise.Acceptance.MdmStewardReview]

# The administrators' manual (`AshEnterprise.Journeys.Manuals`): a PDF per locale
# derived from the approved runs, never approved itself. `mix ash_journeys.manual`
# renders it with this theme, and `mix ash_journeys.manual --check` sits in `check`
# beside `mix ash_journeys.lock --check` (docs/adr/0086, amendment of 2026-12-01).
# Its layout and schema are in `config :ash_paper` above, so a change to either
# shows as `priv/paper.lock.json` drift.
config :ash_journeys,
  manuals: [AshEnterprise.Journeys.Manuals],
  manual_theme: {AshEnterprise.Documents.Paper, :theme, ["carlito"]}

# The CI job that walks the journeys (.github/workflows/ci.yml, `journeys`). `mix
# ash_journeys.approve ci-<run id>` approves a run only when this job of that CI
# run concluded success on its first attempt, and the lock records the job
# (docs/adr/0086, amendment of 2026-11-30).
config :ash_journeys, ci_job: "Journeys (advisory)"

# ... and only when that run checked the tours a reader will be shown of it: the job
# runs with `tours: :all` (test/e2e/journeys/journeys_test.exs).
config :ash_journeys, tours: true

# Where the guides (`AshEnterprise.Journeys.JourneyGuide`) read the lock and the
# approved runs: `priv/journeys/` in this application's directory, as a release
# ships it.
config :ash_journeys, root: :ash_enterprise

# `journey:<id>` in docs/controls.json resolves only while the journey's approved run
# proves it, and as a producer proves the criteria its metadata names
# (`mix ash_compliance.controls.check`).
config :ash_compliance,
  reference_schemes: %{"journey" => AshEnterprise.Journeys.ControlReference}

# Calendars (`display :calendar`: /app/calendar, and calendars the assistant
# composes) cut days in the display zone, read on every request so the
# runtime `DISPLAY_TIME_ZONE` applies. ash_a2ui shifts through Elixir's
# default time zone database, hence the global setting (`LocalTime` names
# `Tz` itself).
config :ash_a2ui, :calendar_time_zone, {AshEnterprise.Platform.LocalTime, :zone, []}
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Reference links (`link` / `links` fields): the registry decides which surface
# a link opens, per actor, and every link carries a server-built href to the
# deep link that re-authorizes the record (`AshEnterprise.Surfaces.Records`).
config :ash_a2ui,
  link_resolver: AshEnterprise.Surfaces.LinkResolver,
  open_surface_url: "/app/r/{surface}/{recordId}"

# ex_money (via ash_money). Do not auto-start the exchange-rate retriever:
# starting it implicitly is deprecated upstream, and an enterprise system wants
# FX rates to be a deliberate, auditable data source rather than a background
# HTTP poll nobody configured. If you need live rates, set this to true or add
# `Money.ExchangeRates.Retriever` to the supervision tree in application.ex.
# ex_money ships its own default CLDR backend (Money.Cldr), which is fine until
# you need locales beyond en. At that point add {:ex_cldr, "~> 2.0"} and define
# a project backend, so the compiled locale set is under your control.
config :ex_money, auto_start_exchange_rate_service: false

# The showcase (AshEnterprise.Showcase): its fault panel is a demo flag, off here and in
# production, on in config/dev.exs; it is read at compile time, because it also compiles
# the fault points in. Model turns replay recorded transcripts unless :live is chosen,
# and live means the in-zone generative profile only.
config :ash_enterprise, AshEnterprise.Showcase, fault_controls?: false, model_mode: :recorded

# Self-registration at /register: off, so a release refuses it and accounts are provisioned
# (`AshEnterprise.Accounts.Changes.RefuseSelfRegistration`). config/dev.exs and
# config/test.exs turn it on; config/runtime.exs reads SELF_REGISTRATION.
config :ash_enterprise, self_registration?: false

# Sign-in through the deployment's OpenID Connect identity provider (ADR 0071). Read at
# compile time, because it decides whether `AshEnterprise.Accounts.User` declares the
# strategy at all: a build whose environment sets OIDC_BASE_URL gets the provider's
# sign-in button, and any other build gets none, rather than a button that cannot work.
# The provider's address, client and secret are read at runtime (config/runtime.exs).
# config/test.exs turns it on.
config :ash_enterprise, oidc_sign_in?: System.get_env("OIDC_BASE_URL", "") != ""

# Every call the OIDC strategy makes to the provider (discovery, token, JWKS, userinfo) goes
# through this client, which trusts OIDC_CA_FILE's bundle when one is set and the default
# store otherwise, and never turns peer verification off (`AshEnterprise.Accounts.OidcHttp`).
config :ash_authentication, :http_adapter, AshEnterprise.Accounts.OidcHttp

# The ontology overlay (`docs/ontology.json`) is generated by the ash_ontology
# package's task from this application's `AshOntology.Source`; `--check` gates
# drift in CI (ADR 0081).
config :ash_ontology,
  source: AshEnterprise.Governance.OntologySource,
  target: "docs/ontology.json"

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
