# ADR 0089 — Missions: goal-bound agent work

- **Status:** accepted (2026-12-04); build steps 1 and 2 built in their packages and adopted here, with suites as
  eval-mode missions (2026-12-04); steps 3 and 4 not built; amended 2026-12-04: a prose criterion with no evidence
  is `insufficient`; amended 2026-12-16: a mission holds its runs to what a person approved; amended 2026-12-20: an approval records the code, policy and evaluator versions, and a grant change is never in a scope
- **Date:** 2026-12-04
- **Decided:** by Luke, 2026-12-04 (the mission as a public `ash_agent` fragment, the done-condition behaviour, the
  judge staying as behaviours in `ash_acceptance`, one evaluation rig)
- **Amends:** [ADR 0056](0056-the-ash-agent-package.md) (a run can carry a mission) and
  [ADR 0058](0058-agent-quality-and-releases.md) (suite cases become missions run in `:eval` mode)
- **Related:** [ADR 0044](0044-documents-are-addressed-atoms-evidence-is-an-assertion.md) (addressed atoms),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (governed invocation),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md) (the proposal shape),
  [ADR 0086](0086-a-journey-is-one-declaration-with-proven-projections.md) (journeys)

## Context

Any Ash application's agent needs to run to a goal and be judged against it. Today nothing does that. The parts exist,
in separate places, and none of them is joined to a run.

Verified on 2026-12-04 against `main` of each repository: this repository at `bd62076d`, `ash_agent` at `c42473d`,
`ash_acceptance` at `4795d5e`, `ash_judgments` at `16b5c2d`, `ash_journeys` at `2355fde`, `ash_compliance` at
`8dd5f48`, `ash_evidence` at `b2d4541`, `ash_provenance` at `ac73afc`, `ash_agent_tools` at `c9af347`, `ash_platform`
at `915e885`, `ash_planning` at `dde71d3`, `ash_a2ui` at `57ed315`, and `ash_ai` 1.4.1 as `mix.lock` pins it.

- **A run has no goal.** An `AshAgent.Run` has an `input` string, `variables`, an optional subject (`subject_type`,
  `subject_id`), a `mode` (`:live`, `:eval` or `:shadow`) and `fixtures`. It has no field for a goal, a criterion or a
  verdict. The words "goal", "criterion", "verdict" and "acceptance" do not appear in `ash_agent`'s `lib/`.
- **"Done" means the answer has the right type.** A final answer is cast to the agent version's `output_type`, and a
  successful cast completes the run. An answer that does not cast gets a repair turn, up to `max_repairs`, and then the
  run fails as `:rejected`. A run that reaches its token budget or a step or tool-call limit waits (`blocked_on
  :budget` or `:limit`) until its host extends or lifts it (the `AshAgent.Run` moduledoc, "One step" and
  "Lifecycle"). Nothing checks whether the answer meets a goal.
- **Criteria and verdicts exist, but only for journeys.** `ash_acceptance` (MIT) declares items and criteria, locks
  each criterion's version and hash (`AshAcceptance.Lock`, `priv/acceptance/acceptance.lock.json`), and compiles
  recorded runs into a `Candidate` of verdicts (`AshAcceptance.Compile`, whose moduledoc calls it "the evidence
  compiler"). `AshAcceptance.Verdict` has seven values: `met`, `not_met`, `insufficient`, `review`, `attested`,
  `unreachable` and `retired`. It orders `not_met` over `insufficient` over `review` over `met`, so unknown is never
  folded into a pass. `AshAcceptance.Gate.check/2` is pure: an `insufficient` criterion passes only with a written
  waiver, and `review`, `not_met` and `unreachable` cannot be waived. But its only evidence is journey runs:
  `AshAcceptance.Evidence.Run` reads an `AshJourneys.Manifest`, and its observations (`rows`, `cell`, `text`,
  `lands_on`, `record`, `judged`) are things a persona sees on a screen. There is no observation of a tool call, an
  effect or a code change.
- **Prose criteria are accepted, and never pass on their own.** `Compile.run/4` takes runtime `prose:` criteria. A
  prose criterion is `review` whatever its judgments say, and never `met` (`AshAcceptance.Verdict`). No test shows a
  candidate compiling from prose criteria with no runs at all.
- **Deterministic checks over agent runs exist, in this repository only.** `AshEnterprise.Quality.Assertions`
  (`lib/ash_enterprise/quality/assertions.ex`) scores a run on what it recorded: `tool_called`, `tool_not_called`,
  `args_match`, `prohibited_effect`, `approval_requested`, `max_steps`, `within_budget`, `schema_valid`,
  `output_matches`, `facts`, `cites`, `surface`, `proposal`, `calls_accepted` and `process_transition`. It runs only
  after the fact, on suite cases started in `:eval` or `:shadow` mode (`lib/ash_enterprise/quality/changes/start_cases.ex`).
  A coding agent's own checks (does it compile, do the tests pass, did it change only what it may) have no typed home
  in any package.
- **There are two judge pipelines.** `ash_acceptance` has its own cascade behind behaviours (`AshAcceptance.Judge`:
  embedder, reranker, decider, verdicter, and `AshAcceptance.Ledger`), configured per host. Its ledger is written by
  the host over its `ash_judgments` ledger, and "this package does not depend on ash_judgments"
  (`AshAcceptance.Ledger` moduledoc). This repository's `Quality.Grader` judges eval replies through `ash_judgments`
  directly.
- **Verdicts have no common type.** Beside the seven above: `Quality.SuiteGate` passes or fails, `ash_judgments` reads
  `in`, `out` or `unknown`, and a process reads how a run ended. All share one rule, that unknown is never a pass.
- **A process routes on how a run ended, not on whether it met its goal.** `RunFinished`
  (`lib/ash_enterprise/execution/run_finished.ex`) carries `status`, and for a failed run its `failure_class` and
  `error_code`. The `agent_run_outcome` service task returns `outcome` (the status) and `error_code`
  (`AshEnterprise.Process.AgentRuns.outcome/1`, `lib/ash_enterprise/process/agent_runs.ex`).
- **Approvals bind a digest, but only for an act.** An invocation's approval binds an RFC 8785 digest of what it
  grants (`AshAgent.Invocation.Approval`, `AshAgent.Digest`). Nothing approves a goal and a budget before a run starts.
  `ash_platform` already has the act this needs: a `human_only` action reaches no system actor and no automation
  principal (`AshPlatform.Security.ActionReach`).
- **Nothing in the loop can refuse a tool result.** `ash_ai`'s `on_tool_end` callback receives the result and its
  return value is ignored (`AshAi.Tools`, ash_ai 1.4.1): it can observe a result, not send it back.
- **The proof seams exist and are mostly unused.**
  - The `ash_judgments` ledger fragment has `run_id`, `step_id`, `tool_call_id` and `invocation_id`
    (`AshJudgments.Ledger.Fragment`). Only the licence reader fills them, by parsing the invocation key
    `run:<run id>:<step seq>:<tool call id>` in host code
    (`lib/ash_enterprise/credentialing/actions/record_licence_finding.ex`).
  - `AshEvidence.AddressedAtom` gives a stored document's parts ids a judge can cite (ADR 0044).
    `AshAcceptance.Evidence.Atom` uses the same addressing, so a host can store its atoms as addressed atoms "without
    changing an id" (its moduledoc).
  - `AshProvenance.Step` has a `:was_generated_by` relation, and `AshProvenance.Plan` names a definition as
    `key@version#hash8`. No explainer names an agent run.
  - `AshCompliance.Ownership.ReferenceScheme` lets a host name proof the package cannot see as `scheme:value`. This
    repository adds `journey:` (`config/config.exs`). `AshCompliance.Ownership.Evidence.record/4` writes an
    `EvidenceArtifact` that freshness counts. No agent run reaches either.
  - An `:operated` journey run, one walked against a running deployment, captures nothing, so it is never acceptance
    evidence (`ash_journeys` README, "Operated runs").
- **The journeys a change touches can be computed.** `AshAgentTools.JourneyImpact` diffs two semantic manifests and
  lists each touched journey with its reasons. Nothing uses it as a check.
- **`ash_planning` solves; it does not decompose.** It is a MiniZinc constraint solver that assigns values to
  variables, with a proposal lifecycle around the result (`AshPlanning.Loop`, `AshPlanning.Fragment.Candidate`).

## Decision

**A mission is the goal-bound unit of agent work. It binds a goal held as `ash_acceptance` criteria, an envelope, a
write scope and an agent version, and a person approves it. A run under a mission is done when a done-condition finds
its criteria met, not when its answer casts. `ash_acceptance`'s verdict is the one verdict for missions, and unknown
or insufficient never passes.**

### 1. The mission is a public `ash_agent` fragment

`ash_agent` gains a Mission fragment that the host instantiates on its own base, as it does the run, step, invocation
and agent version fragments (ADR 0056). A mission holds:

| Field | Content |
|---|---|
| goal | an `ash_acceptance` item: its criteria's ids and versions, and the **criteria lock**, the digest of those criteria's lock entries. Prose criteria are allowed |
| envelope | four meters: prompt tokens, output tokens, tool calls and a deadline (the meters ADR 0056's D6 amendment names) |
| write scope | what the mission may change: records by resource and action, and for a coding mission, paths |
| agent version | the published version the mission runs (in `:eval` mode, a draft may be pinned, as a run may today) |
| subject | the record the mission is about, as a run's `subject_type` and `subject_id` |
| approval | the person who approved, and the digest the approval binds |

- **A person approves a mission.** `approve` is a `human_only` act. The approval binds an RFC 8785 digest
  (`AshAgent.Digest`) over the goal, the criteria lock and the envelope. A change to any of them makes the approval
  stale, and the mission needs approving again. The write scope and the agent version are fixed at approval: changing
  either makes a new mission.
- **A run carries its mission and its criteria lock.** The root run records `mission_id` and the criteria lock it
  started under. A child run (ADR 0056, D6) carries a subset of its root's criteria. A run under a mission takes the
  smaller of its version's limits and the mission's envelope.
- **Durability is a property of missions.** A mission and its done-condition survive a restart: the mission is a row,
  each verdict is recorded before it is acted on, and a run resumes from its journal as it does today.
- **A mission without a goal is not a mission.** A run started without a mission behaves as it does now.

### 2. A done-condition behaviour decides when a run is done

`ash_agent` gains a done-condition behaviour. It runs on a run's final answer, before the run completes, and it hooks
the repair path that `max_repairs` already bounds. It checks the mission's criteria in this order:

1. **Deterministic observations**, over what the run recorded.
2. **The journeys the change touches**, when the mission changed source: `AshAgentTools.JourneyImpact` lists them,
   they are run again, and their runs are compiled as journey evidence, as `ash_acceptance` compiles them today.
3. **Judged criteria**, through the judge behaviours (section 3).

A later stage runs only when the earlier ones found nothing `not_met`, so a failed test costs no judge call. The
verdict routes the run:

| Verdict | Route |
|---|---|
| `met` (or `attested`) for every criterion | the result: the run completes, and its deliverable becomes a proposal (section 6) |
| `not_met` | a repair turn that names the failed criteria and their reasons. When the repairs run out, the run ends as it does today, with its verdict recorded |
| `insufficient`, `review` or `unreachable` | a person: the run waits, and the host opens a task for a person to decide |
| the envelope is spent | wait, as a run waits on its budget today, until it is extended |

**Agent runs become an `ash_acceptance` evidence source.** `ash_acceptance` gains a source over a run's steps,
invocations and audit rows, beside its journey-run source. Its observation kinds are deterministic and read only what
a run recorded, never a model:

- the `Quality.Assertions` vocabulary above, moved from this repository into the package: tools called and not
  called, arguments, prohibited effects, approvals requested, steps, budget, schema, output, facts and citations;
- code kinds: `compile` (the tree compiles), `test` (named tests pass), `probe` (a named command or request gives the
  expected result), `locator` (a named symbol is where the criterion says) and `footprint` (everything the run changed
  is inside the mission's write scope).

The existing `record` observation already covers a business agent's writes. **The prose-only candidate is supported**:
a mission whose goal has only prose criteria compiles, with no runs, to a candidate whose criteria are `insufficient`
(amended 2026-12-04, below): there is no evidence for a person to review, so the criterion waits for a run to record
some, or for a written waiver. `ash_acceptance` proves that with a package test.

**One verdict lattice.** A mission's verdicts are `AshAcceptance.Verdict` values, and the done-condition, the suite
gate, the process outcome and the proposal's check all read them. Unknown or insufficient never passes.

### 3. The judge stays as behaviours in `ash_acceptance`

The judge pipeline stays a set of behaviours in `ash_acceptance` (the `AshAcceptance.Judge` components and
`AshAcceptance.Ledger`). `ash_judgments` is one implementation of them, not a dependency of `ash_acceptance`. The
reason is the licence. `ash_acceptance` is MIT, and hosts outside this repository pin it. A permissive package must not
depend on a package whose licence can differ from its own, so the licence every host relies on stays the one it
chose, whatever its judge is. The package already keeps this boundary for its ledger.

In-loop judging uses the same behaviours: a `verify_with` check runs on a tool's result before the model sees it,
and can send the result back. That needs an `on_tool_end` callback in `ash_ai` whose answer counts, which is an
upstream change (ADR 0070).

### 4. One evaluation rig

This repository's `Quality` suites become missions run in `:eval` mode. A suite is a set of missions, and a case is a
mission whose criteria are its assertions, observed through the agent-run evidence source. The rigs ADR 0058 built
converge on it:

- **suite runs** (`offline`, `replay`, `shadow`, `adhoc`) start eval-mode missions, and `SuiteGate` reads their
  verdicts. A hard assertion is a deterministic criterion, and its `not_met` blocks a release as it does now;
- **judged scores** are judged criteria, `review` until a certified band admits them, which is the rule ADR 0058's
  amendment of 2026-10-31 already sets for gating;
- **certification** (`Quality.Certification`) already reads `ash_acceptance` candidates over journey runs, so it is
  the same candidate and gate over a different evidence source.

An eval-mode mission causes no effects, so the person's act it needs is the suite's publication, as now.

### 5. Proof

- **The verdict and its evidence are recorded with run lineage.** Ledger entries carry the run, step, tool call and
  invocation. The helper that reads the invocation key moves from this repository into `ash_agent`, which defines the
  key.
- **Run artifacts are `ash_evidence` atoms.** Diffs, test reports and transcripts are stored as document versions, and
  the agent-run source's atoms are stored as addressed atoms under them, so a judge cites ids (ADR 0044).
- **Provenance names the run.** An `ash_provenance` step reads "generated by run R under mission M": `:was_generated_by`
  with the run as activity and the mission as plan (`key@version#hash8`).
- **A verdict can count as control evidence.** `ash_compliance`'s control file gains a `mission:` reference scheme,
  beside the `journey:` one, and a mission's verdicts are recorded as `EvidenceArtifact`s under it, so freshness
  applies to them.
- **Processes route on the verdict.** `RunFinished` and `agent_run_outcome` carry the verdict as well as the status,
  so a gateway can route on whether the goal was met.
- **Operated runs capture what they observe.** `ash_journeys` gains capture for an `:operated` run, so a mission
  against a running deployment can prove a journey criterion.

### 6. Results and display

- **A result is a proposal.** A mission's deliverable is a proposal in the shape ADR 0079 sets (the planned proposal
  fragment). Its check comes from the verdict: `met` or `attested` is `passed`, `not_met` is `failed`, and
  `insufficient`, `review` and `unreachable` are `incomplete`, with the verdict as the check code. A person approves
  it, and the freshness fence refuses an apply whose inputs have moved.
- **A mission is shown as an `ash_a2ui` surface**: a step per criterion, the run's timeline and a review per
  criterion, from the existing catalogs (`steps`, `timeline`, `review`). Anything missing is added to `ash_a2ui`
  first.

### 7. Names and scope

- **"Evidence compiler" means `AshAcceptance.Compile`.** Nothing else takes the name.
- **`ash_planning` is not a goal decomposer.** If missions ever need allocation, such as giving child runs to agent
  versions under a budget, that is its role. Nothing needs it yet, so nothing is built for it.
- **Not decided:** tool programs (typed, deterministic glue between tool calls) and smart editing. Both come later, by
  their own records.

### 8. Build order

Each step lands in its package first, and this repository adopts it after.

1. **`ash_acceptance`:** the agent-run evidence source and its observation kinds, and the prose-only candidate. The
   judge behaviours stay.
2. **`ash_agent`:** the Mission fragment, the run binding and the done-condition behaviour.
3. **In-loop judging:** `verify_with`, the `ash_ai` `on_tool_end` veto, and `ash_judgments` implementing the judge
   behaviours.
4. **Proof:** atoms, the provenance step, the `mission:` scheme, the verdict on `RunFinished` and
   `agent_run_outcome`, and operated-run capture.

This repository then moves its suites onto eval-mode missions, adds the mission surface, and adopts the proposal
fragment when ADR 0079's package lands.

## Does it consume ActorContext?

Yes, through what already consumes it, and it adds no query to any check. Who may approve a mission is a grant on the
host's `approve` action, read from the precomputed `ActorContext`, and `human_only` keeps every system actor and
automation principal out. The run executes as the identity `AshAgent.ExecutionIdentity` names today, so the
done-condition reads the run's evidence as that actor. Checking the approval digest is a validation in the action,
not a policy check.

## Consequences

- A run can be judged against what it was asked to do, not only against its output type. A host can let a run finish
  unattended only where every criterion is deterministic or judged by a certified band.
- One criterion language covers a persona's journey, a business agent's run and a code change. Suites, certification
  and missions share one candidate, one gate and one verdict.
- `Quality.Assertions` leaves this repository for `ash_acceptance`, and the suite tables change to name missions. That
  is a migration of this repository's Quality domain.
- Every judged criterion is `review` until a band is certified, so early missions with judged criteria always reach a
  person. That is the cost of never folding unknown into a pass.
- A mission adds a person's act before work starts. A run without a mission still starts as it does now, so a host
  that wants no approval keeps that path.
- `ash_acceptance` grows a second evidence source and must keep its compiler pure: the agent-run source reads rows a
  host fetched, as the journey source reads manifests.

## Amendment (2026-12-04): a prose criterion with no evidence is `insufficient`

Section 2 said a prose-only candidate's criteria are `review`. They are `insufficient`. A `review` verdict asks a person
to look at evidence, and a prose criterion with no run has none to look at; worse, an empty `review` was folded into
`met` by a reader that took "nothing left to review" for a pass. `insufficient` outranks `review`, passes the gate only
with a written waiver, and has no review item. This is what `ash_acceptance` built (`AshAcceptance.Verdict.prose/1`):
a prose criterion is `review` once a run has recorded evidence for it, and `insufficient` before. Unknown still never
passes.

## Built (2026-12-04)

- `ash_acceptance` (step 1): agent runs as evidence (`AshAcceptance.AgentRun`, its `Source` behaviour and `Records`),
  the deterministic observation kinds including the code kinds (`AgentRun.Observe`), agent-run criteria and their pure
  verdict (`AgentRun.Criterion.verdict/2`), judged criteria over a run's atoms (`AgentRun.Judged`), and the prose-only
  candidate.
- `ash_agent` (step 2): the Mission fragment, its approval digest, the run binding (`mission_id`, the criteria lock and
  the envelope's meters) and the staged done-condition behaviour.
- This repository: `AshEnterprise.Execution.Mission` instantiates the fragment, approved by a person (`human_only`);
  runs name it and `AshEnterprise.Execution.Missions.DoneCondition`, whose observed stage reads runs through
  `AshEnterprise.Execution.Missions.AgentRuns` (steps, invocations and the audit log's writes) and whose journeys stage
  reads a journey criterion from the journey's approved run (`AshJourneys.Lock.verify/6`). Its judged stage is
  `AshEnterprise.Execution.Missions.Judge`, off unless `AE_MISSION_JUDGE=1`: an `ash_acceptance` judge whose decide
  and verdict stages are `AshJudgments.Acceptance` over the `:mission_judge` profile, each decision and verdict
  recorded in the application's judgment ledger (`AshJudgments.Acceptance.Ledger`). No band table is certified, so
  a judged criterion the model answers is `review`, and one with no judge, or a judge that is down, is
  `insufficient`: either way a person decides. A `Quality` suite run defines and approves one eval-mode mission per case, whose
  criteria are the case's assertions (`AshEnterprise.Quality.Criteria`); `finish` decides each with
  `Criterion.verdict/2` and records the case's verdict and its check (`met` or `attested` is `passed`, `not_met` is
  `failed`, anything else is `incomplete`). `Quality.Assertions` keeps only the vocabulary; its measuring and the
  scorers moved to `ash_acceptance`.
- Not yet: the suite tables naming missions beyond the run's `mission_id`, certification over agent-run evidence, the
  touched-journeys computation from a code change (step 4), in-loop judging (step 3), and the proof steps (step 4).

## Built (2026-12-14): a page to read missions

`/app/missions` and `/app/missions/:id` (`AshEnterpriseWeb.MissionsLive`, flag `ont_missions`, off by default) show the
missions a person may read: where each stands, what it waits for, each criterion with its verdict, and what its newest
run did. They are generated pages over three computed resources (`AshEnterprise.Execution.MissionReading`,
`MissionCriterion` and `MissionEvent`); nothing is stored.

- A mission has no verdict of its own: it is read from its newest run that is neither a shadow nor a child, for the
  criteria as they are now (`AshEnterprise.Execution.Missions.Reading`). A verdict that is missing, cannot be read,
  was not measured or failed to compute is unknown, and the count of a mission says how many are.
- A verdict counts for a reader only where they may read all it rests on. Where a step, a call or a child run is hidden
  from them, its criteria are unknown to them, and the page says that part is hidden.
- A person who accepts a result ends the mission. It makes no criterion met.
- The page reads and does nothing. A person still decides a run as a whole (`decide`): there is no review or waiver of
  one criterion, and no rule yet on who may give one.

## Amendment (2026-12-16): a mission holds its runs to what a person approved

Section 1 named an envelope and a write scope for a person to approve, and checked them once, when a run started. A
run could then do what the mission did not name, carry on after it was retired, and each run was given the whole
envelope again. A term a person approves now holds while every run of the mission works, and a term nothing holds
cannot be approved. `ash_agent` does this ([ash_agent#74](https://github.com/lukegalea/ash_agent/pull/74),
[#75](https://github.com/lukegalea/ash_agent/pull/75)); this repository takes it at `32e3091`.

- **The write scope is the actions a run may call.** `write_scope["actions"]` names them as `Resource.action`. A run
  is offered no other tool, and a call to one is refused. A scope that names none allows only the reads answered
  inside the tool loop. `:eval` and `:shadow` runs are not held to it, because their calls cause nothing: the suites'
  missions (`AshEnterprise.Quality.Changes.StartCases`) name no actions and still run their cases.
- **`paths` is refused here.** This application changes no files, so it names no `path_enforcer`, and a mission whose
  scope holds `paths`, or any key but `actions` and `paths`, is refused when it is defined.
- **The approval is checked at every call.** A run records the approval digest it started under. Retiring a mission,
  or approving it again on other terms, stops its runs and their children at their next call, `:eval` and `:shadow`
  runs included. A call already executing finishes and is recorded.
- **The envelope is one account.** A mission's prompt tokens, output tokens and tool calls are what all its runs may
  use between them. A run is given what is free when it starts and gives back what it did not use when it ends; a
  start with nothing free is refused. A mission with a meter has one run at work at a time. Runs that ended before
  the upgrade count as spent, so a mission used again and again may need approving again with a larger envelope.
- **What the demo shows.** The demo tenant's missions (`AshEnterprise.Execution.Missions.DemoData`) name the licence
  reader's reads, and the finding where the goal is to record one. None names the activation, so what the
  `asks-nothing` criterion checks afterwards, the scope holds while the run works.

Missions defined before this have an empty scope. Their runs that are already over are unchanged, and a new run under
one may only read: define it again with the actions it needs, and approve it.

## Amendment (2026-12-20): an approval records what the mission is held to

`ash_agent` pull requests 96 and 97 (pinned here) add three things, and this host answers for them.

- **Pins.** `approve` records `code_revision`, `policy_version` and `evaluator_suite` from
  `AshEnterprise.Execution.Missions.Pins`, which reads records that already exist: `DEPLOYMENT_COMMIT`, the
  organization's active policy bundle (`bundle:<hash prefix>`), and the published suites that have been run against
  the mission's agent (`<key>@v<n>:<hash prefix>`). One that has no record answers `nil` and is shown as not known.
  The digest a person is shown is `AshAgent.Mission.Approval.shown_digest/1`, not `digest/1`: it is the digest of the
  mission with the pins as they stand now, and `approve` accepts exactly that.
- **A moved pin needs a new approval.** `Approval.current?/1` compares the pins recorded with what the host answers
  now. A deployment that names a commit therefore stops the runs of every mission approved before it, and again at
  each deploy that changes the commit, until a person approves it again. Missions approved before the upgrade
  recorded nothing, so they are held to the same rule from the first deploy that names a commit.
- **Grant changes.** `changes_access?: true` is declared on `UserRole.assign`, `UserRole.assign_governed`,
  `Offboarding.revoke_credentials` and `Organization.set_approval_posture`. A mission whose write scope names one is
  refused when it is defined, and a call to one under a mission is outside the scope. The flag is written into the
  action's target digest, so a pending approval of `UserRole.assign`, `UserRole.assign_governed` or
  `Organization.set_approval_posture` goes stale once (`Offboarding.revoke_credentials` asks for no approval).
  No host action is declared `migration?: true`: schema changes run as `mix ash.migrate`, not as an action. A later one
  must declare an approval other than `none`, which the verifier enforces.

## Reversal

Nothing is built. Before step 2 lands, drop this record's status to `rejected` and amend ADR 0056 and ADR 0058 back.
After it lands, a mission is an optional fragment: remove the done-condition from a host's run resource and runs
complete on the cast again; the mission rows stay as a record. Moving the agent-run source back out of
`ash_acceptance` means keeping `Quality.Assertions` in this repository as it is today, with no schema change outside
the Quality domain.
