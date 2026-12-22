# ADR 0098 — A forecast is an issued projection, never a fact and never an action

- **Status:** accepted (2026-12-12; amended 2026-12-13: what a person reads, and the weekly schedule)
- **Date:** 2026-12-12
- **Related:** [ADR 0038](0038-models-observe-declarations-decide.md) (models observe; induction proposes;
  declarations decide), [ADR 0041](0041-thresholds-are-dmn-earned-by-calibration.md) (a claim is earned on a
  held-out split), [ADR 0062](0062-planning-proposes-declarations-and-people-commit.md) (planning is for a
  constrained choice), [ADR 0067](0067-a-document-is-a-pure-function-of-recorded-inputs.md) (snapshots pin what
  produced a record), [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0076](0076-what-to-ask-is-what-a-requirement-cannot-yet-decide.md) (asking is declared),
  [ADR 0077](0077-a-candidate-is-judged-against-recorded-history.md) (a candidate is judged against recorded
  history), [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md) (a proposal records its world),
  [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) (what-if is a scenario on the simulation
  twin), [ADR 0096](0096-symbolic-induction-produces-proposals.md) (symbolic induction produces proposals)

## Context

This repository can already record what happened — BPMN instances with their `process_events`, the discrete
business-event ledger, judgments and stewardship verdicts — and, since ADR 0096, search a closed vocabulary for
the declarations that explain recorded cohorts. The next question operators actually ask is forward-looking:
will this open case resolve within a week, and how much should anyone trust that number?

That question has a failure mode the existing doctrine already names in other places: a number computed from
history is not a fact about the future, a model that fits the past is not a causal claim, and an estimate is
not an authority to act. The vocabulary around "not live" is settled by ADR 0080 (seven vocabularies, five
shapes; `world: :operational | :scenario` on planning runs, the simulation twin in
`ash_discrete_business_events`, `:shadow`/`:eval` elsewhere). What is missing is the record shape for a
*forecast* itself and the rules that keep it from being confused with an observation, a scenario, a plan or
an action.

Verified on 2026-12-12, at this repository's `main` and the package versions it locks:

- **No forecast record exists.** Nothing in the tree stores a projection with a pinned information cutoff, a
  runner version and an attached later outcome. `ash_planning` answers a constrained choice
  (`AshPlanning.Fragment.Run` carries `world` and `scenario_ref`); it is not a projection.
- **The history is present.** `ash_bpmn` records instances (status, outcome, timestamps) and a `process_event`
  per transition with `recorded_at`; the host's credentialing slice runs them. That is a logged workflow, the
  only shape a first forecast may honestly use.
- **The induction seam exists.** `AshInduction.Search` runs a bounded, deterministic search over a `Space`
  whose evaluator is the target IR's own checker, and `AshEnterprise.Induction.MappingOps` demonstrates the
  pattern of a closed candidate vocabulary. A forecast model is such a vocabulary: three-valued guards over
  facts plus a closed estimator grid.
- **The split discipline exists.** `AshJudgments.Calibration.Splits` enforces the four-way discipline
  (`optimise` / `calibration` / `test` / `audit`) with a traveling manifest, and the host refuses a colliding
  optimise hash at publication.

## Decision

1. **A forecast is a projection with a pinned information cutoff, stored as a record and never recomputed in
   place.** Three records, on the platform base, in the host (ADR 0070: no package until a second host needs
   the abstract concern):
   - `ForecastSpec`: the target (a subject collection, a horizon, a defined outcome partition), allowed
     features, minimum data requirements, and the objective.
   - `ForecastRun`: pins the **as-known-at** cutoff — not the event time — the candidate model and its
     version, the runner version, the judgments consumed (by digest and version) and the split manifest.
     Stores either a typed result (per-subject probability, the aggregate, intervals where earned, the rule
     program that produced it) **or a typed abstention** with its reason. Never `unknown` → `0`.
   - `ForecastReview`: joins a run to what was later observed, with the observation's own timestamp. Reviews
     attach; they never rebase or rerun the run.
2. **An issued forecast is immutable and reopenable; a working scenario is not a forecast.** The ADR 0080
   scenario (R1 twin) rebases on the latest state, names when its inputs changed, and is exploratory. An
   issued forecast pins its cutoff and inputs and is reopened as the same record. The two never share a
   record shape, and neither is a `Planning` run.
3. **Predictive is not causal, and a model's fit is not an authority.** A candidate that "helped predict on
   later weeks" is not evidence that changing an input improves the outcome; any such statement is out of
   scope until a separately declared design earns it. A forecast never gates an outcome, never activates an
   effect, and never enters a policy check.
4. **Induction discovers; the runner executes; a person reads.** A forecast model is a `Space` over a closed
   forecast-rule vocabulary (three-valued `ash_rules` guards selecting between declared estimators, with a
   baseline otherwise), searched by the existing kernel. The posterior's weight is a search rank — not the
   probability that an outcome occurs. The runner evaluates candidates on the discovery split and reports
   rolling-origin backtests; the calibration split earns any coverage claim; the test split is untouched
   until a claim is frozen.
5. **Three scores never collapse into one confidence badge.** Confidence in an evidence label (a judgment's
   band), the rank of an induced rule, and the uncertainty of a future outcome each have their own
   evaluation, and no surface multiplies or averages them into one number.
6. **The baseline stays visible.** Every forecast run reports the recent-history baseline beside any complex
   model, on the same historical issue dates, whether or not the complex model wins. A third contender — a
   small statistical challenger whose only job is to test whether symbolic complexity buys anything — is
   evaluated beside them.
7. **v1 does not advance a clock.** The first slice forecasts one defined aggregate over a fixed horizon from
   a pinned cutoff, using what happened in the following window. Roll-forward over a virtual clock is a later
   rung: a separate runner, applied only to the simulation twin (ADR 0080), recording per event which rule
   fired on what evidence.
8. **Backtests are rolling-origin and Ash-owned.** At each issue date, fit and select on information available
   then only. A row uploaded late with an earlier event timestamp was *not* known at issue time; the
   as-known-at cutoff is the binding clock. Corpora are the Gate 0 splits, plus one rule: **snapshots of the
   same case never cross the discovery/calibration/test boundary.** Report error, interval coverage, interval
   width and abstention rate; a range with no earned coverage is never labelled by a percentage.
9. **External engines are challengers, not dependencies.** Workflow simulation engines (Simod, Prosimos),
   statistical forecasting libraries (StatsForecast-class), model checkers and BEAM-native numeric kernels
   are benchmarked offline against the same historical issue dates. The source of truth is a small, closed
   forecast-rule format in this repository; any interchange format is a path, never the authoring language.

## Does it consume ActorContext?

The runner receives only a caller-authorized snapshot (the reading actor's grants apply to the read that
builds it), and it writes `ForecastRun`/`ForecastReview` rows through ordinary Ash actions. Search and
evaluation are pure. No forecast record is read by a policy check; no policy check queries a forecast. A
person's reading of a forecast is scoped by the ordinary policies on the subject collection, and a forecast
about a subject the reader cannot read is not disclosed.

## Consequences

- Operators get a replayable answer to "what did we believe, on what evidence, and what happened", and the
  record distinguishes a projection from an observation, a scenario and a plan.
- The induction programme gains its first non-declarative target: a forecast model is searched, evaluated and
  filed like any other candidate, with the same proposals-only discipline.
- Nothing in the serving path changes; a forecast is an artifact people read.
- Cost is real: both records and the backtest harness are new surface, and the first workflow needs enough
  recorded history to make a cutoff meaningful.

## Alternatives considered

- **Treat a forecast as a planning run.** Rejected: planning answers a constrained choice over declared
  actions; a projection is not a choice and cannot be validated by an action plan's checks.
- **Store the projection as a fact admitted to the fact table.** Rejected: it would make a guess
  indistinguishable from an observation and let it decide a rule.
- **Use an external forecasting engine as the source of truth.** Rejected: it moves the vocabulary out of the
  repository, breaks determinism and replay, and makes the baseline incomparable.
- **Advance a clock in v1.** Rejected: without a recorded decision about what an event means, a virtual clock
  manufactures paths; the aggregate over a fixed horizon is the honest first step.

## Reversal

Delete the three records and the runner; every issued forecast remains a historical artifact that nothing in
serving depended on. No fact, judgment, rule or plan is altered by the programme, so nothing has to be
migrated back.

## Amendment, 2026-12-13 — what a person reads of a run, and a model's track record

The section above says that a forecast about a subject the reader cannot read is not disclosed. A run stores one
answer for all its cases, and it and its review name every one of them. This amendment decides how they are read,
before any page shows them.

1. **No person reads the whole answer.** `ForecastRun.result` and `ForecastReview.outcomes` and `counts` are read
   by the system actor only, by field policy, and cannot be filtered or sorted on. That includes the administrator,
   because a grant on a run says nothing about what its cases are about. The runner and the reads below read them
   as the system. A person still reads which run it is: the question, the cutoff, the horizon, the model and
   versions, the digests, and an abstention with its reason. The audit log keeps its copy, like that of every
   audited write, behind its own grant.
2. **A case is read through `CaseForecast`, and only by someone who may read it.** One row per open case, with
   the numbers the run stored and nothing worked out again. The reader must be able to read the process instance
   and the record it is about, each through its own policies. It has no table. A run whose stored answer does not
   hold together is an error as a whole, because a shorter list would pass for a complete one.
3. **What a reader of some of the cases is told about the rest** is that there are some:
   `ForecastRun.cases_withheld`. Not which, not how many, and not the run's mean or its case counts. With those,
   and the rows they can read, they could work out what was forecast for the case they cannot.
4. **These aggregates stay open.** Beside a case: how many settled cases of that age there were and how each stood.
   They are the evidence for the probability, they count the whole organization, and they name nobody. On a run
   that abstained as a whole: how many cases were open. It has no forecast for any case, so there is nothing to
   work out.
5. **`TrackRecord` is computed from runs and their reviews, and not stored.** One row per question, model and
   version. Every run is in exactly one of seven numbers: scored, unobserved, not due, unreviewed, abstained,
   unreadable, withheld. Only a scored run says how good a model is; none of the others is right, wrong or zero. A
   run with a case the reader may not read adds one to `withheld` and nothing to any other number, for the reason
   in 3. Two readers can therefore see two different records, each true of the runs that reader can read in full.
6. **Only the newest run for a cutoff counts.** Issuing again for the same cutoff, with the same model and
   version, supersedes the earlier run in the track record; otherwise one week would count twice. The earlier run
   is counted as superseded and can still be opened as it was issued.
7. **The baseline stands beside a model at the same cutoffs** (Decision 6). A cutoff the baseline has no run for is
   its own number and never a tie. `Claim.assess/2` decides whether a range may carry its percentage, over the
   scored runs only, and the row says how many more it needs.

**Cost.** A reader who lost one case, because it was archived or moved, loses the whole run from their track record.
That is the price of 3, and `withheld` says it happened.

**What reopens this:** a reader who must see a whole run whatever its cases are (an auditor), which would be a
declared capability and not a wider default; or organizations whose track records are mostly withheld.

## Amendment, 2026-12-13 — forecasts are issued and reviewed on a schedule

Until now a run existed when a person or a test made one. `AshEnterprise.Forecast.Schedule` and its worker now issue
and review them, so every question an organization has gets a weekly answer and, later, what happened.

1. **Once a week, the recent-history baseline, for each active spec of each organization.** A learned model is issued
   only by somebody who means to. An organization with no spec gets nothing.
2. **The runner is the only implementation.** The schedule says what is due; `Forecast.Runner` issues and reviews, as
   the process engine's system actor.
3. **The cutoff is the week's Monday, 00:00 UTC**, and not the moment the job ran. The tick is daily, so a missed day
   is made up with the same cutoff and the run knows what it would have known. A week with no run at all stays without
   one: a forecast made after its week is a replay, and the schedule makes none.
4. **One run per organization, spec and cutoff.** A run the schedule made says so (`ForecastRun.scheduled`), and a
   partial unique index holds it to one, so a retry, a second delivery or two nodes at once make nothing twice. A
   person may still issue the question again for the same cutoff; Decision 6 of the amendment above says which counts.
5. **One job per spec and per run.** A failure is retried alone and stops nobody else's.
6. **A run is reviewed on the first tick after its window closes.** One that cannot be reviewed gets no review, and is
   not given a made-up one: the track record counts it as `unreviewed` or `unreadable`, and it is tried again each
   day. A run that abstained forecast nothing for anybody, so no review is due.

**The demo tenant** has a question (does a registration check finish within a week?), a synthetic history of it, and
seven weekly runs with their reviews, all made by the runner. Six of the runs are for weeks that had passed when the
demo was filled, so the track record counts them as issued late.

**Cost.** Reading a question's history is one pass over its cases, per spec and week. An organization with many specs
over the same cases reads them once for each.
