# ADR 0056 — The agent runtime is a separate public package, `ash_agent`, that the host instantiates

- **Status:** accepted (2026-10-23); agent versions built (2026-10-31), see
  [Built](#built-2026-10-31-agent-versions)
- **Date:** 2026-10-23
- **Decided:** by Luke, 2026-10-22 (name, home and boundary)
- **Amended:** 2026-10-29 — dependency versions and the Phoenix edge; see
  [Amendment](#amendment-2026-10-29--dependency-versions-and-the-phoenix-edge). 2026-10-31 — the prompt format (D7) and
  where a version is published; see [Built](#built-2026-10-31-agent-versions). 2026-12-03 — agent-to-agent delegation
  (decision D6) is allowed, bounded; see [Amendment](#amendment-2026-12-03--bounded-delegation-d6). 2026-12-04 — a run
  can carry a mission ([ADR 0089](0089-missions-goal-bound-agent-work.md)); see
  [Amendment](#amendment-2026-12-04--missions-adr-0089). 2026-12-12 — a person may hold a run, and comment on it; see
  [Amendment](#amendment-2026-12-12--a-person-may-hold-a-run-and-comment-on-it). 2026-12-18 — a run's workspace, tool calls,
  checkpoints and objections are rows; see [Amendment](#amendment-2026-12-18--a-workspace-is-a-row)
- **Related:** [ADR 0009](0009-strangler-and-bpmn-are-first-party.md) (first-party platform extensions),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (governed invocation),
  [ADR 0057](0057-actions-declare-their-effects.md) (effects),
  [ADR 0058](0058-agent-quality-and-releases.md) (quality and releases)

## Context

[ADR 0055](0055-consequential-acts-are-governed-invocations.md) and the durable agent runtime need four resources
(invocation, agent version, run, step), one Spark extension and a few behaviours. Most of that is mechanism any Ash
application could use; tenancy, grants, approvals over ash_bpmn, sealing and triggers are this application's. Three
homes were considered: fragments incubated inside this repository behind a boundary test, a separate package from the
start, or waiting for an upstream agent in ash_ai.

Facts that bear on it, verified on 2026-10-23:

- **ash_ai already has the stateless loop.** ash_ai 1.3.0 ships tool approvals (`approve_tool_call` returning `:ask`,
  a resumable `:awaiting_approval` status, `resume/3`), message events from `stream/2` and `AshAi.Transcript`. When
  this record was written the repository still locked 1.1.1; it now locks ash_ai 1.4.1 (`mix.lock`, corrected
  2026-10-29).
- **Upstream is exploring an agent of its own.** The ash_ai maintainer has an unmerged `agent` branch defining
  `AshAi.Agent`, a resource extension with one durable process per agent and compaction, depending on `durable_server`
  and `ekv`. It is not on a release and its design differs from rows-and-triggers durability.
- **The Hex name is taken.** `ash_agent` 0.3.1 on Hex (https://hex.pm/packages/ash_agent, read 2026-10-23) is an
  unrelated project, and it also defines a root module `AshAgent`. A host that installed both would not compile.
- **The `mix ash_agent.*` task namespace is taken in this repository.** The dev dependency ash_agent_tools defines
  `mix ash_agent.describe`, `.validate`, `.search` and fifteen more, and `AGENTS.md` tells every agent to use them.
- **The fragment pattern has precedent here.** `SystemOne.CalibrationRun` instantiates
  `AshJudgments.Calibration.Fragment` through `fragments:` on the platform base. The other house pattern, a library
  resource macro taking `base:` and `base_opts:` (ash_bpmn, ash_mdm, ash_discrete_business_events), keeps triggers,
  policies and the `postgres` block inside the macro's reach.
- **ash_bpmn depends on `phoenix_live_view`.** A package that depended on it could not stay free of Phoenix.

## Decision

**The runtime is a public package, `ash_agent` (app `:ash_agent`, root module `AshAgent`), in its own repository at
github.com/lukegalea/ash_agent. It ships Spark fragments, one extension, one validation and host behaviours. This
application instantiates every resource on `AshEnterprise.Platform.Resource` and supplies everything about tenancy,
authorization, approvals, sealing, audit and scheduling.**

The name is used regardless of the Hex package and of upstream's `AshAi.Agent`. The upstream branch stays context: the
package stays thin over ash_ai's loop and transcript so it can follow upstream, and talking to the maintainer is
useful but gates nothing.

### What the package declares and what the host supplies

| Concern | `ash_agent` declares | The host supplies |
|---|---|---|
| Resources | fragments `AshAgent.Invocation`, `AshAgent.AgentVersion`, `AshAgent.Run`, `AshAgent.Step`: attributes, calculations, actions with their changes and validations, the lifecycle as an AshStateMachine block, identities on non-tenant columns | the resource itself, on its own base; the `postgres` block, table and repo; host names (`AshEnterprise.Execution.Invocation` and so on) |
| Concurrency | fencing and budgets built from a changeset filter plus `optimistic_lock`, so they work with or without AshEvents | nothing |
| Tenancy | none; no action reads a tenant | multitenancy through the base; `use_tenant_from_record?` on every trigger |
| Authorization | no policies | the grant union, `extra_grants`, and which actions are self-service, human-only or machinery-only |
| Executing identity | `AshAgent.ExecutionIdentity` behaviour (`actor_for/1`), called at every claim | an implementation that builds a fresh `ActorContext` from grant rows |
| Approvals | `AshAgent.Approvals` behaviour; the `awaiting_approval` state and digest columns | an implementation over ash_bpmn `HumanTask`, and the trigger that applies decisions |
| Triggers | the trigger names its actions expect, and a template in `usage-rules.md` | the `oban` blocks: worker and scheduler names, queues, crons, `default_actor`, `actor_persister :none` |
| Sealing and audit | marks content attributes `sensitive?` | the AshCloak `cloak` block under the subject's erasure scope; AshEvents through the base |
| Effects | the `AshAgent.Effects` extension and its verifiers | declarations on its own actions ([ADR 0057](0057-actions-declare-their-effects.md)) |
| Governed targets | `AshAgent.Validations.Governed`, taking the host's invocation resource as an option | the option, on each governed target |
| Typed failure | `AshAgent.BusinessError` | mapping of integration errors to failure classes |
| Explorer | `AshAgent.Execution.Source` behaviour and the entry shape | the sources registry and the read-only projection |
| Telemetry | `AshAgent.OpenTelemetry`, one module that pins the GenAI attribute names | attaching it |
| Evaluation and releases | the fixtures-only executor (`mode: :eval` and `:shadow`) as part of the invocation fragment | suites, runs, case results and release manifests, as host resources ([ADR 0058](0058-agent-quality-and-releases.md)) |

### Boundary

The package depends on ash, spark, ash_ai, ash_state_machine and ash_oban. It does not depend on Phoenix, ash_bpmn,
ash_events, ash_cloak or anything from this repository. Its dependency tree allows exactly one Phoenix edge, ash_ai ->
ash_json_api -> phoenix (see the [amendment](#amendment-2026-10-29--dependency-versions-and-the-phoenix-edge)). Its
own CI enforces that: `mix deps.tree` reaches no `phoenix*` package by any other route, and an xref check fails on any
reference to `Phoenix*`, `AshEnterprise*` or `AshBpmn*` from the package's own code. Its fragments declare no
`multitenancy` block, no `oban` triggers, no policies, no relationship to a host resource, no identity naming a tenant
column, no `cloak` block and no actor-context type. Its test suite instantiates the fragments on a plain `Ash.Resource`
test base over Postgres, which shows a host other than this one can use them.

### Distribution and names

- **A git dependency only.** This repository consumes it as `{:ash_agent, github: "lukegalea/ash_agent"}` with a row in
  `docs/BLEEDING-EDGE.md`. There is no Hex publication while the Hex name belongs to another project, so that row's
  path to a Hex release is "none planned".
- **No mix tasks in the `ash_agent.` namespace.** They would collide with ash_agent_tools' tasks.
- **Public and generic.** The package, its docs and its examples carry no application-specific domain content. Worked
  examples use a synthetic clinic credentialing scenario.
- 0.x, with clean breaks allowed while this repository is its only consumer.

### What it does not own

Scope a durable agent runtime is sometimes given, and where it goes here instead:

| Concern | Where |
|---|---|
| Conversation memory | the run's append-only step journal; no separate memory store |
| Governed memory namespaces, embeddings and retrieval | deferred; pgvector is enabled and unused |
| Agent-to-agent delegation and multi-agent routing | allowed, bounded, from 2026-12-03 (D6): child runs with a narrowed toolset and a budget carved from the root run; see [Amendment](#amendment-2026-12-03--bounded-delegation-d6). An omp session still never prompts an agent (`lib/ash_enterprise/agents.ex`) |
| Provider-specific integration packages | not part of this package; integrations reach governed invocation through the host |
| Evaluation suites and release manifests | host resources ([ADR 0058](0058-agent-quality-and-releases.md)) |
| Workers and process coordination | none; ash_oban generates workers from host triggers, and ash_bpmn stays the coordinator |

## Does it consume ActorContext?

Not directly, by design. The package names no actor-context type and builds no actor. It calls the host's
`ExecutionIdentity.actor_for/1` at every claim, and this host's implementation returns a fresh `ActorContext` from grant
rows ([ADR 0055](0055-consequential-acts-are-governed-invocations.md)). Every policy on the instantiated resources is
the host's, so the rules that checks never query and never use `forbid_if` for row access apply unchanged.

## Consequences

- The boundary is a dependency list, checked by the package's CI, rather than a convention inside one repository.
  Application-specific content stays out by construction.
- A second host can adopt the runtime by instantiating the fragments on its own base and implementing three behaviours.
- The cost is a public surface fixed early. It is kept small (four fragments, one extension, one validation, three
  behaviours, one telemetry module) and stays 0.x.
- Two changes now land in two repositories: the package first, then this repository moves its git lock.
- Anyone who also wants the unrelated Hex `ash_agent` cannot install both. That is accepted.
- If upstream `AshAi.Agent` lands with a different model, the overlap is resolved then: the package is thin over
  ash_ai's loop, so following upstream means replacing the loop driver, not the records.

## Reversal

While this repository is the only consumer: copy the fragments into `lib/ash_enterprise/execution/` as host modules,
drop the git dependency and its `docs/BLEEDING-EDGE.md` row, and keep the resources, tables and migrations, which
already belong to the host. Renaming the package (for example to reach Hex) is a module rename across the fragments
and the host's `fragments:` lists, with no data migration, because no table name comes from the package.

## Amendment, 2026-10-29 — dependency versions and the Phoenix edge

- **ash_ai and req_llm are upgraded wherever they are needed.** Decided by Luke on 2026-10-22. This repository, the
  first-party libraries and the package move to the ash_ai and req_llm releases the runtime needs when they need them.
  A library's merge is not held for a downstream consumer's release milestones: library pull requests stay additive
  where they can, merge on green CI, and consumers whose code calls a changed API hear about it before the merge.
- **The tree allows one Phoenix edge.** Found on 2026-10-27 while building the package: ash_ai (1.3 and later) depends
  on ash_json_api, which depends on phoenix unconditionally, so a package that uses ash_ai cannot keep Phoenix out of
  its dependency tree. The boundary check therefore allows exactly the edge ash_ai -> ash_json_api -> phoenix, and still
  fails on any other route to a `phoenix*` package and on any reference to `Phoenix*` from the package's own compiled
  code. The Boundary section above is corrected to say so. Making ash_json_api's phoenix dependency optional upstream
  would remove the edge.
- **The lock.** Context said this repository still locked ash_ai 1.1.1, which was true on 2026-10-23. It now locks
  1.4.1.

## Built, 2026-10-31: agent versions

- **The fragment.** `AshAgent.AgentVersion`: `key` and `version` (unique together), `instructions`, `model_profile`,
  `toolset` (each target as `"Resource.action"` with its target digest, the one invocations use), `limits`
  (`max_steps`, `max_tool_calls`, `deadline` in seconds, `token_budget` in tokens, `max_repairs`), `output_type`,
  `source` (`:code` or `:authored`), `baseline_id`, `content_hash`, and the publish-time `authority` and
  `requesterless`. Lifecycle `draft → published → retired`, one way. Versions are rows, not temporal (decision D11,
  as for process and decision definitions under [ADR 0049](0049-temporal-resources-are-the-validity-substrate.md)).
- **Agents declared in code.** `use AshAgent.Agent` with the key, instructions, model profile, tools as
  `{resource, action}`, limits and output type. `register_from_code` is the code sync: it returns the key's latest
  version when the content hash is unchanged and writes nothing, and otherwise writes the next version as a draft.
  The content hash covers each tool's digest, so a changed tool also makes a new version.
- **The prompt format (decision D7): plain text.** The decision was to adopt a logic-less subset of dotprompt only if
  it fit cleanly after reading the specification, and otherwise to use plain text with `Transcript.fingerprint` as
  identity. Read on 2026-10-31 (https://google.github.io/dotprompt/reference/frontmatter/ and
  https://google.github.io/dotprompt/reference/template/): the template language is Handlebars-based, and an
  implementation MUST support the documented Handlebars features, `#if`, `#unless` and `#each` among them, and the
  helpers `json`, `role`, `history`, `media` and `section`. The specification defines no logic-less subset or
  conformance level, so a subset would not be dotprompt, and there is no Elixir renderer to conform to. The
  frontmatter's useful fields (`model`, `tools`, `input`, `output`, `config`) are already columns of the version.
  So `instructions` are plain text with no template language. A version's identity is its `content_hash` (SHA-256
  over RFC 8785 canonical JSON of its content); what a model was shown at a step is identified by
  `AshAi.Transcript.fingerprint/2` over the instructions and the tools the step offered, recorded on the step by the
  run.
- **Publishing is a governed invocation.** The fragment's `apply_publish` refuses a draft with a toolset target that
  declares no effects (read through `AshAgent.Effects.Info`, via `AshAgent.Invocation.Target.resolve/1`), or whose
  declaration or input schema changed since the draft was written, or with a limit unset. Here it is a governed target
  ([ADR 0055](0055-consequential-acts-are-governed-invocations.md)): four eyes, an administrator other than the
  requester, expiring after seven days. `request_publish` checks the draft first, so a draft that cannot be published
  opens no approval, and then asks through `invoke`; there is no second approval path. The approval binds the draft's
  `version_number`, so a draft revised while it waits goes stale. This application also requires the in-zone model
  profile ([ADR 0042](0042-in-zone-inference-leaving-the-zone-is-a-disclosure.md)) and, for an automation authority, a principal this build
  declares (`Execution.Validations.Publishable`). Both publish actions are `changes_authority`: an automation
  principal never publishes an agent.
- **Authority (decision D13).** A version's runs act as the requester unless the publisher names an automation
  principal, as an argument of the request the approver approves. `requesterless` is allowed only with an automation
  authority, and only at publish.
- **Pinning and drift.** A run pins a version's id and calls `AshAgent.AgentVersion.Definition.check_pinned/1` before
  each step: the version must be published or retired, and every toolset target must still have the digest it had
  when the version was written. Otherwise the run fails closed with `AshAgent.AgentVersion.DefinitionDrift`
  (`:definition_drift`). Publishing version 2 changes nothing about version 1, so a run pinned to it carries on;
  `latest_published` is what a new run starts on.
- **Where a version is published: in a tenant, not in the platform organization.** The plan placed code-declared
  agents in the platform organization as baselines that tenants fork, the way processes and decisions are
  ([`Process.Resolver`](../../lib/ash_enterprise/process/resolver.ex)). That organization has no people, so nobody
  there could be the four eyes, and process baselines are published by a deploy task rather than approved. Agent
  baselines are registered there from code (as the `seed` system actor) and never published there. A tenant copies
  the latest one with `fork_for_tenant`, which reads it through `Resolver.agent_baseline/1`, the named cross-tenant
  read, records it as `baseline_id`, and writes nothing when the tenant already holds that content. The tenant then
  publishes its copy under its own administrators' approval, and its runs pin the copy. Who a run acts as, and whether
  it may run with no requester, are tenant choices, which is where automation principals and their start grants
  live.
- **Not built here.** The boot-time sync that registers every declared agent into the platform organization: no
  agent is declared in code yet, so it lands with the first one (the run and assistant tickets). Tenant-authored
  agents beyond `create_draft` and `revise_draft` wait for decision D16.
- **Tests.** Package: `test/ash_agent/agent_version_test.exs`. Here:
  `test/ash_enterprise/execution/agent_version_test.exs`.

## Built, 2026-10-31: agent runs

- **Rows and a trigger, not a process.** `AshAgent.Run` (here `Execution.Run`, table `exec_agent_runs`) is one run of
  a pinned agent version and is its own checkpoint: `step_seq` is the pointer and `lease_epoch` the revision.
  `AshAgent.Step` (here `Execution.Step`, `exec_agent_steps`) is its journal, one row per message, appended only by the
  run's `record_step` inside its fenced transaction and never changed. Steps are not audited (the content-ledger
  pattern of `AI.ModelCall`); the run transition that commits with each one is.
- **One `:step` job is one model call.** `claim_step` takes the next epoch under `optimistic_lock(:lease_epoch)`, so
  a duplicate job loses before any model call, and checks the deadline, drift of the pinned version, the step and
  tool-call limits and the token budget. The step then rebuilds the executing actor from grant rows
  (`Execution.Identity.actor_for/1` with the run), the conversation from the journal and the tools the version offers
  that actor, and calls ash_ai's tool loop once, with no transaction open, through
  `Execution.AgentRuntime`: the in-zone profile only, through `AI.Models.GuardedReqLLM`, so each call is a `ModelCall`
  whose caller is `run:<run id>:<step seq>` and a repeated call shows under the same name. Each message is recorded
  under the fence: `record_step` is filtered on the epoch and on the `step_seq` its caller read, so an append from a
  superseded worker or a stale copy changes nothing.
- **Tool calls.** Only Ash `:read` actions whose declaration does not reach outside run in the loop, as the executing
  actor. Every other call stops the loop and becomes an invocation keyed `run:<run id>:<step seq>:<tool call id>`,
  requested as the person who started the run (`Identity.requester_for/1`) with the run as its parent
  (`Validations.OwnsParent` accepts only a run the requester started), in the same transaction as the step that made
  the call. A step repeated after its worker died reads each call's invocation by that key and its recorded result;
  nothing runs twice.
- **Who may start one (decision D13).** `start` is self-service, and `Identity.run_principal/3` refuses anyone without
  the agent's start grant ([ADR 0043](0043-automation-authority-is-a-grant.md)). The run
  executes as the version's publish-time authority: the person, or the named automation principal acting for them.
  Either way the grant is read again at every step, every tool call the run requests and every claim of one, so a
  revoked start grant fails the run, or the call, as `:denied` before another model call or target runs.
  Requesterless runs are still refused: nothing starts a run with no person yet.
- **Wake-up and recovery.** `needs_step` is derived over the run's invocations, never counted.
  `AshAgent.Run.Changes.Wake` on `Execution.Invocation` enqueues `:step` when one of a run's invocations finishes;
  the `:step` sweep finds a lost wake-up and `:recover` re-queues a running run whose lease expired. Both triggers run
  on their own queue, `:agent_runs`.
- **Output.** A final answer is cast to the version's `output_type`; one that does not cast gets up to `max_repairs`
  repair turns, then the run fails as `:rejected` (`output_uncastable`).
- **Cancellation.** `request_cancel` (by grant) cancels the run and its invocations that have not started; an
  executing one records the request; nothing done is undone.
- **Sealing.** `input`, `output` and each step's `parts` are sealed under the subject's erasure scope, as an
  invocation's arguments are (built 2026-11-01, AGT-32; see "Erasure of a run" below).
- **The assistant on runs (AGT-33).** Each answer at `/app/agent` is a run of `AshEnterprise.Assistant.Agent`, an
  agent declared in code, sealed under its thread's scope (the thread is the start's subject). Its fourteen tools are
  computed `:read` actions on row resources (`Ash.DataLayer.Simple`, effects `read_only?`), so a run takes each in its
  loop and none is an invocation: the lookups read, the composer and the four proposals change nothing, and confirming
  a proposal is the person's own act on the page. The page follows the run over PubSub and records the answer from
  its journal however the run ends; a run that outlives its page is picked up again when the thread is reopened. A
  tenant runs it once an administrator registers and publishes it (four eyes) and grants members its start.
  (Amended 2026-11-04: the proposals are gone. The toolset names the nine target actions themselves, each declaring
  `approval: :confirm`, so a call to one is requested as the person and the answer ends at the request; the person's
  Confirm runs it. See [ADR 0055](0055-consequential-acts-are-governed-invocations.md#amendment-2026-11-04--the-assistants-changes-are-requests).
  Every tenant re-publishes the changed declaration.)
- **Not built here.** Budget reservation and `extend` (AGT-30, "Built, 2026-11-01: run budgets" below), waiting on a
  person (AGT-31, below), requesterless starts.
- **Tests.** Package: `test/ash_agent/run_test.exs`. Here: `test/ash_enterprise/execution/run_test.exs`, and in the
  durability tier `run_resume_test.exs` (F1), `wakeup_test.exs` (invariant 9) and `cancellation_test.exs`
  (invariant 5).

### Erasure of a run (built, 2026-11-01)

A clinician who asks to be erased while audit retention applies must be erased from every copy an agent run made of
them: its input and answer, each journal message, each tool call's arguments and result. One scope seals them all,
so one shred reaches them all ([ADR 0024](0024-audit-retention-and-erasure.md)).

- **A run names what it is about.** `start` takes `subject_type` and `subject_id` (the package reads the record as the
  starter, so a record they cannot read is refused like one that does not exist, and leaves it in the changeset
  context as an invocation's `request` leaves its subject). `Changes.SealingScope` seals the run under that record's
  `erasure_scope_id` when it has one, and otherwise, as before, under the requester's own scope.
- **Its steps and its tool calls follow it.** A step takes the run's scope (`Changes.FromRun`). A tool call takes the
  scope of the record its target acts on when that record has one (ADR 0055's rule), and otherwise its run's: the
  model wrote the arguments from what the run was given and read. A direct request with neither keeps the
  requester's scope.
- **Shredding reports, it does not delete.** Once the scope is shredded, `Step.parts`, `Invocation.args` and
  `result`, and the run's `input` and `output`, read as `AshEnterprise.Erasure.Shredded`, and `Step.recorded?` and
  `Invocation.recorded?` are false. The rows, their order in the journal, their transitions and the audit hash chain
  stay; the audit log only ever held ciphertext or nil for these fields (spike S2), so the chain still verifies.
  Nothing new lands under a shredded scope, so a run about an erased subject cannot start.
- **One scope per row.** A run about one subject that acts on a record sealed under another seals that call under
  the record's scope; content that mentions several people lives under one of them, as the scope model says.
- **Tests.** `test/ash_enterprise/execution/run_erasure_test.exs` (F11).

## Built, 2026-11-01: waiting on a person

- **The same wait as a tool.** A run that needs something only a person knows calls `human_input_request`
  (`Execution.HumanInput.request`, `intent: :propose`, self-service). Like any tool call that is not a read, it becomes
  an invocation. Its target writes nothing and returns an `AshAgent.Invocation.Dispatch`, so the invocation is
  `dispatched`: no lease, no job, bounded only by its `deadline_at`, seven days out. The run waits with `blocked_on`
  `:tools`, as on any tool call, and `needs_step` stays false while the invocation is open.
- **The task opens with the dispatch.** `Changes.OpenInputTask` on the invocation's `dispatch` opens a standalone
  `HumanTask` (`"invocation.input"`) in the same transaction, through `AshBpmn.Changes.RequireApproval`. Its one
  candidate is the invocation's owner, the person the run acts for. The task is due, and the engine expires it, at the
  dispatch's deadline.
- **One door.** `HumanTask.answer` (human-only, `intent: :approve`) completes an input task with outcome `answered`
  and the answer as the task's comment. `HumanInput.check/2` refuses every other door on an input task (approve,
  reject, resolve, complete), and refuses `answer` on any other task.
- **Collected by a sweep.** The `:collect_input` trigger (sweep only, every minute) finds a `dispatched` question
  whose task is completed or cancelled. Its action (`Actions.CollectInput`) completes the invocation with
  `complete_external`, the answer as its `result`, which ash_agent records only on a row that succeeds. That write
  wakes the run, and the next step reads `{"answer": ...}` as the tool call's result. A cancelled task fails the call
  as `:rejected` (`input_withdrawn`). An expired one fails it as `:timeout` (`deadline_passed`), as `:reconcile`
  fails any dispatch whose deadline passed.
- **Days of waiting are rows.** While a run waits on a question or a four-eyes approval, no Oban job exists for it or
  its call. Every sweep finds nothing to do, and the run's lease epoch does not move. The durability tier proves this
  over days of moved clocks (`human_wait_test.exs`). The battery proves the same seam on its own instantiation of the
  run fragments (`battery/test/base_integration/agent_human_wait_test.exs`).
- **Not built here.** Who a run waits on is read from its open invocation; `blocked_on :human` is unused. The answer
  is stored in the task's comment, which is not sealed under the run's erasure scope as its tool calls are. The question is not shown in
  the task board's subject summary.
- **Tests.** Package: `test/ash_agent/invocation_paths_test.exs`. Here: `test/ash_enterprise/execution/human_input_test.exs`
  and, in the durability tier, `human_wait_test.exs`.

## Built, 2026-11-01: run budgets

- **The unit (decision D14).** Tokens: the input and output tokens each model call's usage reports, the same numbers
  its `AI.ModelCall` row records. Cost from priced usage is not built.
- **Hold, then settle.** The budget is columns on the run: `budget_limit` (the version's `token_budget` at start),
  `budget_spent`, `budget_reserved` and `budget_holds` (each unsettled hold, keyed by the lease that took it). Just
  before its model call a step holds what is left (`reserve`); after the call, however it ended, it settles
  (`settle`: the hold released, the call's tokens added to `budget_spent`) before it records anything that could start
  the next call. Both are machinery-only.
- **Never past the limit under concurrency.** `reserve` and `settle` write under `optimistic_lock(:budget_lock)`, and
  `reserve` is also filtered on `budget_spent` plus the holds staying within `budget_limit`; so of two reservations
  read from one row at most one is written, and one that meets a concurrent write reads the row again and retries a
  bounded number of times (`AshAgent.Run.Budget`). Neither uses an atomic update, which the audit wrapper refuses.
- **Exhaustion (F8).** A step whose reservation is refused, or a claim of a run that has spent its limit, leaves the
  run `waiting` on `:budget` with `error_code: "token_budget"`, and no model call is made. `extend` (through the grant
  union, so an administrator, not the nurse who started the run) raises the limit and queues the run again in the same
  transaction; it is audited like every run transition.
- **What a hold does not bound.** A worker that dies between `reserve` and `settle` leaves its hold; the run's next
  lease releases it. Usage is known only after a call, so one call can use more than it held, and a worker that
  outlived its lease settles after the next lease took the remainder: both are recorded as spent, and the run waits on
  its budget at its next claim. The limit bounds what a run starts, and the record shows any overrun.
- **Root runs.** Holds are keyed by the run and lease that took them, so a child run (Phase 6, decision D6) can hold
  on its root's row. No run has a parent yet: every run is its own root. (Since 2026-12-13 a run may have one, and
  its grant is held on its parent's row: see the amendment of that date.)
- **Tests.** Package: `test/ash_agent/run_test.exs` ("the token budget"). Here, in the durability tier,
  `test/ash_enterprise/execution/budget_test.exs` (invariant 8).

## Built, 2026-11-04: a process waits for an agent

- **The shape.** A process starts a run, waits for it, reads how it ended and routes on that: a service task
  (`start_agent_run`) that promotes the run's id as `run_id`; a receive task correlated on `routing.run_id`, with a timer
  boundary for the timeout; a service task (`agent_run_outcome`) that promotes `outcome` (`completed`, `failed` or
  `cancelled`); an exclusive gateway on `routing.outcome`. On a timeout the boundary's branch runs `cancel_agent_run`, so
  the run does not keep working for a process that stopped waiting, and then goes to the same outcome task and
  gateway, with `cancelled` routed to the timed-out end. All three are entries of
  `AshEnterprise.Process.ActionInvoker`, implemented in `AshEnterprise.Process.AgentRuns`.
- **Why not `ash:call`.** The engine calls a callable as its own actor, which this application's policies do not know,
  and a run belongs to a person. The registry entries run as the instance's starter, as the service tasks that name a
  declared target do (ADR 0055, "BPMN service tasks through invoke").
- **A redelivery starts no second run.** The run's key is the engine's invocation key, `bpmn:<instance>:<token>:<node>`;
  a redelivery finds the run with that key. The run names its instance (`process_instance_id`).
- **The message.** A run that reaches a final state writes a CloudEvents 1.0 envelope, `Execution.RunFinished`, in the
  same transaction (`Changes.EmitRunFinished`, on the actions that can end a run): `id` is `<run id>:<lease epoch>`
  (column `event_id`), `source` is `/execution/runs/<run id>`, `subject` is the run's id, `data` says how the run ended
  and nothing it said, because the audit log keeps a plaintext copy of every change and a run's output is sealed. The
  resource is audited, so the envelope reaches the processes through the audit log and the trigger sweep as every
  other event does. `source` and `id` are the table's identity: a second envelope for the same run and epoch is
  refused.
- **Routing reads the run, not the message.** The message only says a run finished; the second service task reads how,
  from the run, as the starter.
- **Reordered and repeated messages.** The receive task declares a `lookback` of ten minutes, so a run that finishes
  before the process reaches its wait (it was started, and the process died before the token moved) is found when the
  token parks. A message delivered twice, or replayed by a cursor put back, finds no token waiting: one advance. The lookback is a
  window, not a guarantee: a run that finished more than ten minutes before its token parked (a worker that died and
  was redelivered after the claim timeout and its backoff, a sweep that was down) is not heard, and the token waits
  for its timer. That is why the timeout branch reads the run's outcome after stopping it: a run that completed is
  reported as completed, late, not as timed out.
- **Two gaps in the trigger plumbing, closed.** The sweep was fanned out only to tenants with a published message
  subscription, so a tenant whose only listener was a parked receive task was never swept
  (`Subscription.trigger_tenants/0` now includes tenants with a token parked at a message catch). And a tenant's cursor
  was created by the first sweep, at the newest event, skipping everything before it; it is now also created at a
  tenant's first process instance (`Bpmn.Cursor.ensure!/1`), at the mark as of that moment.
- **Cancelling.** An instance that is cancelled takes its runs with it: the run trigger `:cancel_with_instance` finds
  queued, running or waiting runs whose instance is cancelled and cancels them, each announcing itself like any other
  final run. Cancelling an instance also cancels its call-activity children (ash_bpmn B3), in one transaction, recording the
  actor and reason on each `:instance_cancelled` event; a run a child started is found by its own instance's status,
  so the trigger needed no change.
- **Not built.** The definition's automation principal (the run starts as the starter only). The run's output is not
  available to the process (a process that needs the answer reads the run, as the starter, in a service task of its
  own). Run cancellation does not cascade to children (decision D6, Phase 6; it does since 2026-12-13).
- **Fault points.** `:process_agent_run_started` (the run exists, the token has not moved), `:agent_run_finished_announced`
  (the run is final and announced, neither committed) and `:process_agent_run_outcome_read`.
- **Tests.** Durability tier: `test/ash_enterprise/bridge/workflow_waits_for_agent_waiting_for_human_test.exs` (a kill at
  each hop; a finish before the wait and a duplicate finish advance once; cancelling the instance; the timeout).
  Battery: `battery/test/base_integration/process_agent_run_test.exs` (scenario 9).

## Amendment, 2026-12-03 — bounded delegation (D6)

Decided by Luke on 2026-12-03. D6 was settled on 2026-10-23 as "Phase 6, by amendment of this ADR"; this is that
amendment, brought forward for a native agent engine built on `ash_agent`. The limits below follow published results
on recursive language models: on a code-QA benchmark every level of recursion past the first lowered accuracy (66.0,
56.0, 54.0, 44.0 by depth).

**An agent may start a child run, through a governed `delegate` tool, within these bounds.**

- **What a child is.** A run of a *published* agent version, narrowed at start: its tools are a subset of both its own
  pinned toolset and the parent's effective toolset, its write scope is within the parent's, and its instructions are
  filled from the version's declared variables. A narrowing only removes authority, so it needs no publish and no
  second administrator; the narrowed spec (the tools' digest, the scope, the variables and the decision that chose
  them) is recorded on the child run. Anything that needs *more* authority than the parent has is a draft and a
  proposal, never a runtime child.
- **Depth.** One by default. A tool-free model query (no tools, no writes) is not a child run and is allowed at any
  depth. A second level is allowed only under a published coordinator version whose children are read-only. Never
  deeper.
- **Budget.** The holds this ADR built for run budgets are keyed so a child holds on its root's row; a child is
  granted at most 40% of what remains, and the parent keeps at least 40%. The unit widens from tokens (D14) to four
  meters: prompt tokens, output tokens, tool calls, and a deadline. Exhaustion is F8 as before, on the child.
  (Replaced on 2026-12-13: a child that runs out ends. See the amendment of that date.)
- **Approvals do not travel.** A child's tool calls are approved as any run's are, by a person on the invocation's
  approval task. A parent never approves its child's calls, a child never approves its parent's, and the `delegate`
  call is itself a governed invocation that the Gate rules on.
- **What comes back.** A typed envelope: status, a short summary, claims that point at handles (tool results, files,
  child steps) rather than copies, artifacts, the checks the child ran, and the budget it used. The child runs a
  self-check before it returns.
- **Concurrency.** Children that only read may run alongside each other; children that write run one at a time.
- **Cancellation.** Cancelling a run cancels its children (the gap recorded under "a process waits for an agent").
- **Telemetry.** A child's trace is a child of its parent's span, with one correlation id across the tree.
- **Unchanged.** An omp session (`AshEnterprise.Agents`) still exposes reads only and never prompts an agent; the
  no-nesting rule in that module's documentation stands for omp. Delegation exists only between `ash_agent` runs,
  through the `delegate` tool.

Built on 2026-12-13: see the amendment of that date.

## Amendment, 2026-12-04 — missions (ADR 0089)

Decided by Luke on 2026-12-04, in [ADR 0089](0089-missions-goal-bound-agent-work.md). The package gains two things,
and a run without a mission is unchanged.

- **A Mission fragment.** A mission binds a goal held as `ash_acceptance` criteria and their lock, an envelope of the
  four meters the D6 amendment names, a write scope and an agent version. A person approves it as a `human_only` act,
  over a digest of the goal, the criteria lock and the envelope. A run under a mission records the mission and its
  criteria lock, and a D6 child carries a subset of its root's criteria.
- **A done-condition behaviour.** On a final answer, before the run completes, it checks the criteria: deterministic
  observations, then the journeys the change touches, then judged criteria. `met` completes the run; `not_met` takes a
  repair turn on the path `max_repairs` bounds; `insufficient`, `review` and `unreachable` wait for a person; a spent
  envelope waits as a spent budget does.

The helper that reads an invocation key (`run:<run id>:<step seq>:<tool call id>`) for ledger lineage moves into the
package, which defines the key. Not built.

## Amendment, 2026-12-12 — a person may hold a run, and comment on it

A run could be cancelled, and not held. The package gains `pause` and `resume` on the run fragment
([ash_agent #67](https://github.com/lukegalea/ash_agent/pull/67)), and this application a `Comment` resource. Nothing
else that acts on a run changes: narrowing what a run may do stays a revision of its mission and a new approval
([ADR 0089](0089-missions-goal-bound-agent-work.md)), and a pending write is still approved, refused or asked about on
its task.

- **A paused run claims no step.** `paused_at` is in `needs_step`, so no trigger, sweep or wake-up finds the run, and
  in the filter of `claim_step`'s own update, so a claim that races the pause happens before it or not at all. The
  pause is in the row, so a restart does not lift it.
- **What it does not stop.** A step already claimed finishes and is recorded, and the next one waits. A tool call the
  run already asked for is not held: it is decided and run on its own row, and its result waits for the run. To stop
  those, cancel.
- **The clock goes on.** A paused run keeps its deadline. One resumed after it fails as `timeout` at its next step.
- **Who may.** A person whose grants let them write runs. Having started the run is not enough. Both are `human_only`
  ([ADR 0059](0059-version-number-is-an-optimistic-lock.md)), so no system actor and no engine reaches them, and the
  package refuses an automation principal and any call made from inside an agent's work, which the person's own grants
  would otherwise carry. Neither is a tool, an API route or an agent protocol command.
- **Twice, or too late.** Pausing a paused run, resuming one that is not paused, and either on a finished run are
  refused with the reason. A pause that meets a worker's write on the same version of the row is refused as stale, and
  is asked again.
- **It is seen.** A paused run is a `shelved` item of [ADR 0092](0092-attention-is-state-and-advice-is-not-command.md)'s
  list. One that waits for a review stays blocked: pausing it says nothing about whether it met its criteria.
- **A comment is for people.** `Execution.Comment` holds what a person says about a step of a run, or about a
  declaration by its symbol id. It is append-only and sealed under the run's erasure scope. No model is given one: it is
  not in the journal a model reads, in no tool and in no trace, and it has no provenance address to ask about.
  Recording one moves nothing, whatever it says.

No page offers the three acts yet. They are called through `AshEnterprise.Execution`.

## Amendment, 2026-12-13 — bounded delegation is built, and a child that runs out ends

The delegation of the 2026-12-03 amendment is built: `AshAgent.Delegation` in the package
([ash_agent #68](https://github.com/lukegalea/ash_agent/pull/68),
[#69](https://github.com/lukegalea/ash_agent/pull/69) and
[#70](https://github.com/lukegalea/ash_agent/pull/70), whose own
[ADR 0001](https://github.com/lukegalea/ash_agent/blob/main/documentation/adr/0001-bounded-delegation.md) has the
mechanism), adopted here on `AshEnterprise.Execution.Run`.

**Decided by Luke on 2026-12-13: a child run that uses up its budget, its steps or its time ends.** Its parent is told
`exhausted`, never a success. It cannot be extended, and it does not wait, because waiting would hold its parent up. The
parent goes on, and may start another child if it has budget left. This replaces "Exhaustion is F8 as before, on the
child" in the amendment of 2026-12-03. A run that is not a child still waits on its budget until someone extends it, as
F8 says.

What this repository adds to the package:

- **Who may ask.** `delegate` is self-service for a person's own run ([ADR 0052](0052-self-service-actions.md)). A run
  that executes as an automation principal comes in by a grant path of its own,
  `AshEnterprise.Security.Checks.AgentDelegation`, because self-service admits no principal. Either way the person needs
  the start grant of both agents, and the agent that delegates must have been published with the tool. `hold_grant` and
  `settle_grant` are machinery-only.
- **Whose it is.** A child belongs to the same organization and person as its parent, keeps its correlation id and
  trace, names the process instance its parent names, and is sealed under its parent's erasure scope, so erasing a
  subject erases what every run of the tree was given and said. A run's instruction variables are not sealed, so a child
  is given none, and an agent whose instructions need one cannot be delegated to.
- **Its calls.** Each is a governed invocation that asks for its own approval, reads the person's grants as they are
  then, and is recorded like any run's. The `delegate` call is bound to one version of the other agent, and the review
  packet names it. One that is refused has the `error_code` `delegation_refused`, and why, which can repeat what the
  model wrote, is in its sealed `rejection_details`
  ([ash_agent #71](https://github.com/lukegalea/ash_agent/pull/71)).
- **What does not cross.** A run that is not live (`:eval`, `:shadow`) has its `delegate` call answered from its
  fixtures and starts nothing. An agent run is not part of a scenario ([ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md)), so none is
  started in one.
- **The budget.** A run's `budget_spent` includes its children's, each from when it ended, and nothing here adds it up
  over runs. The trace says so where it shows a run's tokens.
- **Where it is seen.** The execution explorer names a child's parent and lists the runs a run started, each with how it
  stands. Only a child whose report reached its parent is a success; one that ran out, did not answer readably or in
  time, failed or was cancelled is named as that.
- **An agent that does it.** The demo data publishes `credentialing.file_reviewer`, which has the licence reader read a
  credential's documents. Nothing else registers it.

Two details differ from the amendment of 2026-12-03. A child's budget is held on its parent's row, not its root's. And a
child under a mission carries no criteria of its own: the mission's done-condition judges its parent, with the child's
report as one of its tool results and the child's calls, writes and model calls counted with the parent's, so what a
criterion forbids or limits holds for the whole tree.

## Amendment, 2026-12-13 — a run says how it is doing

A run's status says what it is waiting for and not whether anything is still happening. A run whose worker has died is
`running`, a run whose sweep is not coming is `queued`, and a parent that waits for a stuck child is `waiting` like any
other. `AshAgent.Run.Reading` (package) reads a run from what is recorded, and `AshEnterprise.Execution.RunReadings`
gathers the facts here, for a run and for every run under it:

- **What is said.** The last sign of progress, how long it has been silent, and one reading with its reasons: `moving`,
  `thinking`, `waiting_on_person`, `stalled`, `paused`, `not_known`, or how the run ended. The status is said beside it
  and not replaced.
- **What is progress.** A turn of the model that was recorded, or a call that succeeded by itself. A claim, a recovery,
  a resume, a raised budget, an approval and a call a person settled or answered are not.
- **What a stall rests on.** A lease that ran out and was not taken back, claims that came to nothing
  (`claims_since_turn`, a new column of the run), or work that was due and was not picked up, each against a limit
  declared here: 120 seconds for the last progress of a run that is moving, 300 for a pick-up, 180 for a lease, 3 claims.
  Every trigger sweeps once a minute, so one missed sweep is not a stall, and neither is silence alone.
- **What is not known is said.** A fact that is missing, or that the reader may not read, gives `not_known` with its
  name. It never gives `moving`, and it does not hide a stall that is known.
- **A child that is stuck is seen from above.** A run that waits for it reads `stalled` and names it, and `stuck` names
  every stalled run below, however well the run itself does.
- **An approved call that has not run is `approved_not_run`.** Only a call that ran is `done`.
- **Who may.** Runs, journals and calls are read as the person asking, in their tenant. A run they may not read has no
  reading. A call made for them counts as theirs to read without a grant, as in the assistant. Where they may read the
  run and not all that is under it, that part is not known.

Nothing acts on a reading: no trigger, policy or notice asks for one. The attention list
([ADR 0092](0092-attention-is-state-and-advice-is-not-command.md)) does not use it either. It leaves out a run that waits
on its own calls, and a stalled one would be an item it does not have today.

## Amendment, 2026-12-18 — a workspace is a row

Work an agent does in an isolated checkout leaves four kinds of record, and `ash_agent` now ships a fragment for each
(`AshAgent.Workspace`, `AshAgent.ToolCall`, `AshAgent.Checkpoint`, `AshAgent.Objection`; with `AshAgent.Roles`, the
instruction text of the planner, coder, reviewer and verifier roles, whose `{{variable}}` placeholders are the
variables a version's instructions already take). This application instantiates them on the platform base in
`AshEnterprise.Execution`, as `Workspace`, `ToolCall`, `Checkpoint` and `Objection` (tables `exec_agent_workspaces`,
`exec_agent_tool_calls`, `exec_agent_checkpoints`, `exec_agent_objections`).

- **The package records; the host does.** A workspace row says a checkout exists, was made ready, failed or was torn
  down. Making and removing the checkout is the tool layer's, and nothing here runs git.
- **Machinery writes, a person reads.** `provision`, `mark_ready`, `mark_failed`, `tear_down`, `record` (tool call and
  checkpoint), `raise_objection` and `heed` are `machinery_only` (ADR 0059). Reads are self-service for what the person
  can read through the run.
- **Setting an objection aside is a person's act.** `override` is `human_only`, an update, so it takes a role grant
  (Administrators hold it), needs a written `resolution_note`, and stamps `resolved_by` from the actor, never from
  input. A block that is overridden stays on the record.
- **Ownership follows the run.** Each row takes its owner from the run it names
  (`AshEnterprise.Execution.Changes.FromRunId`); a workspace provisioned before its run takes its mission's. A row
  that names neither, or a run outside the tenant, is refused.
- **Content is sealed.** A tool call's `args` and `result`, and all seven checkpoint fields, are sealed under the
  run's erasure scope (ADR 0024). Their place in the journal stays. An objection holds a gate's own text (its name,
  a path, a reason, markers), which is not what the run held, and is not sealed.
- **Ledgers are not audited.** Tool calls and checkpoints are append-only ledgers of their own (`audit?: false`), as
  steps are; workspaces and objections are audited.
- **What is not built.** A coder child mission carrying an edit set (ADR 0082) waits on two things: the declared write footprint
  (`edits` on `AshAgent.Effects`, open as `ash_agent` pull request 90) and a decision on what a mission's edit set is,
  since ADR 0082's edits are record edits and a coder changes files (its amendment lists the question). The roles are text a host writes into a version
  (`AshAgent.Roles.instructions/1`); nothing yet publishes four role versions.

`AshAgent.Install.execution_resources/2` writes the plain form of these four resources into a host with Igniter. This
application's are hand-written, because they add the run's ownership and the sealing above.
