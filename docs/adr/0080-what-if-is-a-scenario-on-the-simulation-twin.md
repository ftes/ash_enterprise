# ADR 0080 — What-if is a scenario on the simulation twin, and every act carries its execution context

- **Status:** accepted (2026-12-06), built in part; see the 2026-12-06 and the two 2026-12-13 amendments
- **Date:** 2026-11-19
- **Related:** [ADR 0058](0058-agent-quality-and-releases.md) (effect-free evaluation runs, and why they do not use a
  rolled-back transaction), [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (a consequential act is a
  governed invocation), [ADR 0043](0043-automation-authority-is-a-grant.md) (the automation principal and the
  intersection rule), [ADR 0067](0067-a-document-is-a-pure-function-of-recorded-inputs.md) (snapshots pin what
  produced a record), [ADR 0077](0077-a-candidate-is-judged-against-recorded-history.md) (a candidate is judged
  against recorded history), [ADR 0078](0078-values-explain-themselves.md) (every explanation step carries its execution
  context), [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md) (a proposal records its world)

## Context

People ask "what if": what would the schedule look like with one more clinician, what would this plan do if demand
doubled, what would a new band table admit. Several parts of this repository and the packages it depends on already
answer a version of that question, each with its own word for "this is not the real thing". Nothing says how those
words relate, what a not-real run may touch, or how a what-if result is kept from being applied as if it were real.

Verified on 2026-11-19, at this repository's main and the package versions it locks:

- **Seven vocabularies say "not live", in five shapes.**
  1. `ash_planning` (`lib/ash_planning/fragment/run.ex:151-162`): a planning run has
     `world: :operational | :scenario` and a `scenario_ref` naming the scenario a `:scenario` run is about.
  2. `ash_agent` (`lib/ash_agent/run.ex:370`, `lib/ash_agent/invocation.ex:586`): an agent run and each of its tool
     calls have `mode: :live | :shadow | :eval`.
  3. `ash_discrete_business_events` (README, "The simulation twin"): a ledger is emitted with a `SimulationEvent` twin
     in its own table. Twin rows carry `simulated: true` and a required `simulation_run` label, and a simulation drain
     keys its checkpoints `sim:<name>.<region>:<run>`. There is no `world` attribute: the twin is the label.
  4. System One banding (`lib/ash_enterprise/system_one/banding/step.ex:59`; the `ash_judgments` banding fragment):
     `mode: :live | :shadow`, recorded on the banding row. Beneath it, the `ash_judgments` cache has
     `:live | :replay | :shadow`, where a `:shadow` observation "never materialise[s] into facts".
  5. Quality suite runs (`lib/ash_enterprise/quality/suite_run.ex:17,193`): `mode: :offline | :shadow | :adhoc`, each
     running its cases as agent runs in `:eval` or `:shadow`. (ADR 0058 also lists a `replay` mode, recorded there as
     not yet built.)
  6. `Intervention.simulate` (`lib/ash_enterprise/execution/actions/simulate_rerun.ex`): what a rerun would do now,
     checked as the person asking, creating nothing.
  7. `ash_paper` (`lib/ash_paper/snapshot.ex:23,40`): a render's snapshot has `world`, `:operational` by default. The
     field is `AshOpenLineage.Snapshot`'s, typed `:operational | :scenario`, and it is inside the snapshot's digest.
- **This application has `:eval` and `:shadow`, and no `:scenario`.** `AshEnterprise.Execution.Identity`
  (`lib/ash_enterprise/execution/identity.ex:70,174`) runs an `:eval` or `:shadow` agent run as the `evaluator`
  automation principal, whatever its version was published to run as.
- **Effects outside live are suppressed in one place.** A tool call of an `:eval` or `:shadow` agent run is never
  claimed unless its target is a read that stays inside the application; any other call is answered from the run's
  fixtures and marked `simulated` (`ash_agent`, `lib/ash_agent/invocation.ex`, "Invocations of a run that is not
  live"). Two other paths reach outside without an invocation: a BPMN service task calls the host's
  `AshBpmn.ActionInvoker` (`lib/ash_bpmn/action_invoker.ex`), which receives no execution context, and an
  `ash_operations` operation called directly (`lib/ash_operations/run.ex`) hands its request to the transport with no
  notion of one.
- **Banding does not consult its mode before materialising.** `Banding.Step` records `:mode` on the banding row and
  then routes every band to the materialiser. Nothing calls it with `:shadow` today, so no shadow fact exists, but
  nothing stops one.
- **A scenario plan can be applied as live.** A planning `Candidate` (`lib/ash_planning/fragment/candidate.ex`) has no
  `world`; `:propose` takes the run id, and `:apply` checks disposition, correctness and freshness, never the run's
  world.
- **Simulation runs share projection rows.** The twin keeps two runs' events and checkpoints apart, but a projector's
  grain function (`projections/drain.ex`, `apply_event/2`) maps both runs' events to the same grain row, so two
  replications overwrite each other.
- **Simulated candidates are not compared on common random numbers.** Two candidate plans simulated against the same
  scenario draw independent randomness, so a difference between them mixes the plans' effect with sampling noise.
  Common random numbers, with a dedicated stream per source of randomness, is the standard remedy (A. M. Law,
  *Simulation Modeling and Analysis*, the chapter on variance-reduction techniques).
- **Two mechanisms look like scenario engines and are not.**
  - A transaction rolled back at the end: ADR 0058 (lines 60-64) rejects it for effect-free runs "because
    `before_transaction` hooks and notifiers fire anyway". The same holds for a what-if.
  - AshEvents replay: it requires a `ClearRecordsForReplay` module that clears the resources' records before replaying
    into them (`ash_events` at the locked `bd5f497`, `usage-rules.md:46-58`). Replay rebuilds the live tables in place.
- **There is no shadow-projection mechanism to build on.** `ash_events_projections` documents versioned blue/green
  rebuilds (`lib/ash_events/projections/rebuilder.ex:32-41`) and its registry defines `bump_version`
  (`registry.ex:63-72`), but nothing calls it: a rebuild truncates and replays in place, the blue/green path is a
  docstring, and the tutorial on it is a scaffold. Its `TimeTravel` and `Operations.Verify` replay the log in memory,
  for one grain or for a diff against the live table.

## Decision

**A what-if is a run in the `:scenario` execution context over the simulation twin. Every act carries one of four
execution contexts, set by the machinery that started it and never by its input. Outside `:live` nothing reaches
outside the application and nothing is written to operational state, and a scenario's result is never applied: taking
it live is a new live act.**

1. **The vocabulary is closed: `:live | :scenario | :eval | :shadow`.** Each changes one thing about the act:

   | Context | Inputs | Definition | Runs as | Writes |
   |---|---|---|---|---|
   | `:live` | the real ones | the published one | its authority | operational state |
   | `:scenario` | a declared hypothetical over the real ones | the published one, or a candidate | the person asking | only rows labelled with the scenario |
   | `:shadow` | the real ones, beside live work | a candidate | the `evaluator` principal | only rows labelled shadow |
   | `:eval` | fixtures | a candidate | the `evaluator` principal, in the evaluation tenant | only the run's own records |

   A preview that runs nothing (`Intervention.simulate`, `AshDecisions.Trial`) is a read, not a context: it executes
   nothing and records nothing.

2. **Set by machinery, inherited, never raised.** A context is set where a run starts: from a planning run's `world`,
   an agent run's `mode`, a simulation run's label, a suite run's mode. Everything the run causes inherits it. No action
   accepts it as an input on a child, and no child is ever more live than its parent.

3. **Stamped on invocations and audit first; a policy-visible check later.** An invocation records it in the `mode`
   it already has. The platform stamps it into audit event metadata as `execution_context`, beside the correlation id.
   An audit event written before this, or by a path that has not adopted it, reads as "not recorded", never as
   `:live`. Exposing it to policies as a check is a later decision; a context never authorizes anything, it only
   refuses.

4. **The seven vocabularies map onto it, and keep their names.**

   | Vocabulary | Values | Context |
   |---|---|---|
   | planning run `world` | `:operational`, `:scenario` | `:live`, `:scenario` |
   | agent run and invocation `mode` | `:live`, `:shadow`, `:eval` | the same |
   | simulation twin | real ledger; twin row with `simulation_run` | `:live`; `:scenario` |
   | banding `mode` | `:live`, `:shadow` | the same |
   | suite run `mode` | `:offline`, `:shadow`, `:adhoc` | `:eval`, `:shadow`, `:eval` (an `:adhoc` run never satisfies a gate) |
   | `Intervention.simulate` | — | a read; no context |
   | document snapshot `world` | `:operational`, `:scenario` | `:live`, `:scenario` |

   `:operational` is not renamed to `:live`: `world` is part of `AshOpenLineage.Snapshot`'s digest, and renaming it
   would change the digest of every snapshot already stored. The `ash_judgments` cache modes say where an answer
   comes from (the model, the ledger, a candidate instrument), not where its effects go; they compose with a context
   rather than map onto it.

5. **Outside `:live`, nothing reaches outside and nothing feeds operational state.**
   - An agent tool call is answered from fixtures, as today.
   - A BPMN service task's `ActionInvoker` receives the context and, outside `:live`, refuses with a typed error or
     calls a stub the process declares for that action.
   - An `ash_operations` call made outside an invocation reads the context and, outside `:live`, refuses or answers
     from a declared fixture.
   - A `:shadow` banding records its band and materialises no fact.
   - A missing, unknown or unreadable context refuses: it is never assumed live. A host stamps `:live` explicitly at
     the points where live work starts. Because a library that refused an unstamped call would refuse every existing
     caller, the library changes ship with the host's stamping, as a contract change announced to its consumers first.

6. **A scenario result is never applied.** A planning candidate's `world` is copied from its run at `:propose` and is
   not an input. `:apply` refuses a `:scenario` candidate with `scenario_world`. No action changes a candidate's world.
   To act on what a scenario showed, a person starts an operational run, which may pin the scenario's choices, and its
   candidate is checked, approved and applied like any other.

7. **No rolled-back transaction and no in-place replay serve as a scenario engine**, for the two reasons in Context.
   A scenario writes only labelled rows, and a rebuilt projection is built beside the live one, never over it.

8. **Simulation projections key on the run.** A projector over the twin declares itself a simulation projection, and
   its grain includes the simulation run; a verifier refuses a simulation projection whose grain lacks it. Two runs
   produce two sets of rows.

9. **Candidates are compared on common random numbers.** Every random draw in a simulation is seeded by
   `(subject, random_stream_id, replication_id)`: the entity the draw is about, the named source of randomness, and the
   replication. The same draw comes out whichever candidate is simulated, and different replications draw
   differently. A draw without a `random_stream_id` is refused rather than defaulted. The seed derivation and the
   generator are recorded on the simulation run, so a run can be reproduced.

10. **The scenario ladder is the plan of record.** Each rung is usable on its own:

    | Rung | Status at 2026-11-19 | Next |
    |---|---|---|
    | R0 as-of read | Working, narrowly: the temporal resources (`CalendarEvent`, `SourceIdentity`, `SystemOne.Fact`) | — |
    | R1 simulation twin | Working: separate table, run label, namespaced checkpoints | — |
    | R2 isolated projection | Not built (see Context) | `ash_events_projections` builds a versioned projection from the log while the current one serves, verifies it against the live one, and promotes it atomically and reversibly |
    | R3 candidate compare | Working for decisions (`AshDecisions.Replay`); unsound for simulated plans | Decisions 6 and 9 |
    | R4 model-version snapshot | The release manifest exists, without kinds for mappings or planning models | Those kinds, in a later change |
    | R5 data branch | Not built | Later: a database clone, masked by `ash_greenmask` |

## Does it consume ActorContext?

Yes, without changing it. A `:scenario` run reads the real inputs as the person asking, through the usual grants, and
writes rows they may write; a person who cannot read a schedule cannot simulate it. `:eval` and `:shadow` runs keep
executing as the `evaluator` principal (ADR 0043's intersection rule), whose roles exist only in the evaluation
tenant. The execution context adds no grant and no check that queries: it is a value on the run, read where an effect
would happen, and it only ever refuses.

## Consequences

- A what-if result cannot become live by accident: the guard is on the apply action, and the only road to live is a
  new live run.
- "What would this have done" is a query: over an agent run's invocations, a scenario's labelled rows, or a shadow
  banding's bands.
- Every place that reaches outside has to know its context. Two library paths (BPMN service tasks, direct operation
  calls) and the banding step change, and a host stamps `:live` where live work starts. Until it does, those paths
  refuse; that is the cost of never assuming live.
- Simulation projections hold one row set per run, so twin tables grow with replications and need a retention rule
  when a host runs many.
- Common random numbers make simulated candidates comparable at the price of declaring a stream for every source of
  randomness.
- The first host to adopt the guard, per-run rows and common random numbers is the clinic demo application.
- Four words for "not live" remain in package APIs. The mapping, not a rename, is what makes them one vocabulary.

## Reversal

- **The vocabulary** is a value on runs and audit metadata. Dropping it removes the stamp and the refusals in the BPMN
  invoker, operations and banding; the per-package words still work, without a shared meaning.
- **The apply guard** is one validation on `:apply` and one copied attribute on `:propose`. Removing them lets a
  scenario candidate be applied again, which is the defect this fixes.
- **Common random numbers** is the seeding function. Reverting to independent draws keeps simulations working and makes
  candidate comparisons noisy again; runs record their seeding, so old runs stay reproducible.
- **R2 on a shadow projection** could instead replay the log in memory with `TimeTravel` and `Verify`, which is cheaper
  to build and costs O(events) per read. Switching is a change to the rung's engine; nothing else here depends on which
  one it is.

## Amendment, 2026-12-06 — what is built

Phase 2a built the parts of this decision that sit on the effect path. Each line says where it is proved.

- **Decision 3, the stamp.** `Platform.Changes.StampCorrelation` stamps `execution_context` on the audit metadata of every
  write: `live` for the platform's own actions, the instance's context for a write a process step makes, and nothing for
  a process step whose context is missing or not one of the four. The audit explainer reads a missing or unrecognised
  stamp as "not recorded", never as live. An audit event written before the stamp keeps reading as not recorded.
- **Decision 5, the two library paths.** A process instance records its context, a service or send task reaches its
  callee only in `:live` (otherwise a stub the process declares, or a typed refusal), and a declared operation call sends
  only in `:live` (otherwise the section's stub, or a typed refusal). A missing, unknown or unreadable context is refused
  in both, with a stub declared or not. This host states `:live` where its own live work starts: every process start in
  `lib`, and every declared operation call through `Integration.Operations.Live`. A call refused for its context
  classifies as denied for a governed invocation, and an outbound delivery refused for it is not retried. The battery
  proves the seam end to end (`effects_outside_live_test.exs`): no `:scenario`, `:eval` or `:shadow` process run or
  operation call reaches the provider's transport or the disclosure gate.
- **Decision 6, the apply guard**, in `ash_planning`: a `:scenario` candidate is refused with `scenario_world`.
- **Decisions 8 and 9, per-run projection rows and common random numbers**, in `ash_discrete_business_events` and
  exercised by the battery (`simulation_per_run_rows_test.exs`, `crn_identity_test.exs`, `planning_plan_dependent_compare_test.exs`).
- **Decision 3, a row's own mode, and the lineage transport** (2026-12-08). An agent run, each of its tool calls and a
  quality suite run stamp `execution_context` from their own `mode`; a planning run stamps its `world` on every write of
  its machinery, and a check result from its candidate's run. `StampCorrelation` reads a supplied context ahead of its
  `live` fallback, and an unreadable one stamps nothing. The lineage transport carries the context in its host metadata
  and a run facet, refuses to post a non-live event to an OpenLineage backend, and stores the run tagged with it, so
  `/app/lineage` tells a scenario, evaluation or shadow run from live. Outbound fan-out delivers only an event stamped
  `live`; an unlabelled one is not proof of live work.

**Not built:** the `:shadow` banding still records its band and materialises a fact, so decision 5's banding line is
open, and the scenario ladder beyond what is listed above. A context the host did not state is refused where the effect
would happen, so a path that has not adopted the stamp finds out at its first effect rather than by one that should not
have happened.

## Amendment, 2026-12-13 — a world is part of the address

Which world a page shows is part of its address: `?world=<ref>`, beside `?as_of=` and `?ctx[...]`. A ref names records that
already exist. It is not a store, and no list of worlds is kept. No ref is live, and nothing else is.
`AshEnterprise.Worlds` says what a ref means; `ash_a2ui` (admin catalog 3.55.0 or later) reads and acts through it.

| Ref | Names | State |
|---|---|---|
| `plan:<scenario_ref>` | the planning runs asked for under that `scenario_ref`, with their candidates and check results | built, at `/app/planning` |
| `sim:<simulation_run>` | a run of the simulation twin | not available: no resource of this application has rows of one |
| `mission:<id>` | a workspace | never a world |

The last two are refused with the same words whatever id follows. `sim:` becomes readable when a projection keyed on its run
(decision 8) exists here.

**Reading.**

- `config :ash_enterprise, :world_resources` lists the resources with rows of a world, each with its path to the run that
  names it. A read of any other resource in a world refuses the page, with no records and a line that says so. The same
  holds when a relationship, a filter or a count reaches one. Refusing was chosen over an empty table because an empty
  table reads as "this plan has none".
- What a resource declares itself (calculations, aggregates, the filters of its read actions) is not narrowed by a query.
  `preview_status` read the live tasks for a scenario's candidate too. It now answers `scenario` and reads nothing. A test
  holds the list of what the three resources declare, so the next one is read before it is added.
- A ref that is malformed, unknown, another organization's or not the person's to read shows nothing. The last three are one
  answer: before any read, the person must be able to read a run of the scenario in their tenant. That is a read, not a
  policy check, so no check queries. The label is made from the ref alone.
- A page that does not read worlds shows no records when its address names one. `AshA2ui.World.Plug` answers for every
  address of the browser pipeline and for every live navigation, with the page of `AshEnterpriseWeb.WorldAddress`,
  because the launcher, the designers, the assistant and the hand-written pages would each have ignored the parameter
  and shown live records.

**Acting.**

- The provider sets `execution_context: :scenario` and the ref on every action (decision 2). No input names either.
- What may be done is a closed list, `AshEnterprise.Worlds.actions/0`: a candidate's `approve`, `reject` and `fork_world`.
  Every other action is refused before it runs. So is one whose world cannot be read.
- `StampCorrelation` still stamps a write that states no context as `live`; it labels and does not refuse. So the list is
  closed, and `AshEnterprise.Worlds.Changes.KeepToWorld` refuses, on every audited resource, a write that carries a world and
  is not of it, or whose context is missing, unreadable or live.
- **How far the context reaches.** It is under `shared:`, so it reaches an action called with the caller's context
  (`Ash.Context.to_opts/1`, `scope:`). It does not reach an action called with only `actor:` and `tenant:`, an Oban job (its
  arguments hold ids), or a process start (`StartProcess` and the others state `:live`). An action that does any of these is
  not on the list. Putting one there needs the context carried by that path first. The amendment below does that for one job.
- A subscription that starts a process from a scenario's act starts it in `:scenario`, from the stamp. Its service tasks are
  then refused or answered by a stub (decision 5), but its human tasks are tasks in a person's list. No such subscription
  is shipped.

**Making one.** `fork_world` is a generic action of `Candidate`. It asks for a run with the model version and binding of one of
the person's own runs, under a `scenario_ref` the server makes, and answers with the ref. The amendment below has the run
solved. No action changes the world of a run or a candidate, and none promotes
one (decision 6).

**What still reads live on a page in a world:** the shell around it (the menus, the attention badge, the command palette and
its search), and a page that a link opens. An exported file does not name its world. The line at the top of the page offers
the live records and a fork; it does not list the worlds there are.

**Not built:** worlds on any other page. `lineage/diagram.ex`, `process/flight_diagram.ex` and `AshEnterprise.Agents.BriefDecision`
do not say that they know worlds, so the library does not call them in one.

## Amendment, 2026-12-13 — a copied plan is solved

`fork_world` asked for a run and nothing solved it, so a copied plan stayed empty. A run now enqueues
`AshEnterprise.Planning.RunWorker` when it is asked for, in the transaction that writes it. There is one solver: the
worker, the one-at-a-time session and the check pipeline of [ADR 0062](0062-planning-proposes-declarations-and-people-commit.md)
are used as they are.

**How the job stays in its scenario.** Its arguments are the run's id. The run's `world` and `scenario_ref` are set when it is
asked for and no action changes them. Every later write takes its context from a row: preparing, starting and ending the run
from the run, a candidate from its run, a check result from its candidate. The lineage event states the run's world.

**What the job reads and writes.** It prepares the run from the asker's own tasks and calendar, as of a cutoff of its own, and
solves the week that cutoff is in. So a copy has the same model, binding and person as its source, and the same inputs only as
far as nothing changed since. It writes the run, its candidates and their check results, sealed under the run's existing erasure
scope; it opens none. Evaluating the weekly requirements writes no `Decisions.Evaluation` row for a scenario, because that row is
evidence of a live decision and has no world. The definition is pinned in the run's snapshot either way. Nothing is approved or
applied, and `apply` still refuses a scenario.

**What the page says.** The run names the run it is a copy of (`forked_from_run_id`) and that run's scenario, both written by the
server. `standing` says how far it has got, and the detail says it in a sentence, with the reason when it was not solved: no
model file, no `prlimit`, out of time or memory. The page does not follow a solve; it says to reload.

**What a deployment needs** is in [the deploy runbook](../runbooks/deploy-and-rollback.md#what-the-planning-solver-needs).

**An operational run** asked for with `Run.request` is solved the same way: see the amendment of
[ADR 0062](0062-planning-proposes-declarations-and-people-commit.md).
