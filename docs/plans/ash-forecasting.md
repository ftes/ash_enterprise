# The forecasting programme

- **Status:** partly built (2026-12-12): F1–F3 and the real-corpus backtest harness landed, F1–F3 met on
  fixtures; F1's bar on recorded history is **not met** (no tenant here has weeks of it); F4 gated. Runs are issued and
  reviewed weekly since 2026-12-13.
  Decisions: [ADR 0098](../adr/0098-a-forecast-is-an-issued-projection.md).
  Sibling: [the Ash Synthesis programme](ash-synthesis.md) whose kernel and split discipline this programme
  uses.
- **Scope:** the *engine* side — records, runner, backtesting and the induction seam. A forecast lens in the
  workbench UI consumes these records and is a separate programme.

## §0 What already exists (verified 2026-12-12)

| Capability | Where | Role here |
|---|---|---|
| Recorded workflow history | `ash_bpmn`: instances (`status`, `outcome`, timestamps) + a `process_event` per transition with `recorded_at` | the only honest corpus for a first forecast |
| Three-valued guards over facts | `ash_rules` IR + `Evaluator.Set` (`in`/`out`/`unknown`) | the predicates a forecast rule selects on |
| Bounded symbolic search | `ash_induction` kernel (`Search`, `Posterior`, checkpoint/resume) | discovers candidate forecast models |
| Four-way split discipline | `AshJudgments.Calibration.Splits`, enforced at calibration and MDM replay | the evaluation corpora |
| Proposal lifecycle | ADR 0079 resources + the review queue's `:induction_proposal` kind | how a learned model is filed and read |
| Worlds and rungs | ADR 0080 (R0 as-of reads, R1 simulation twin, …) | where a scenario differs from an issued forecast |
| Snapshots | ADR 0067 (`AshOpenLineage.Snapshot` digests) | what pins a run's inputs |

**Not present:** any forecast record, any runner, any rolling-origin harness, any calibration of an interval.

## §1 Doctrine (non-negotiable)

1. Predictive ≠ causal ≠ authoritative. A model that predicted later weeks is not evidence that changing an
   input improves an outcome; that claim needs its own design and is out of scope.
2. Induction discovers; a separate runner executes and evaluates; `ash_planning` is consulted only when there
   is a real constrained choice. An induction rank or posterior weight is *not* the probability of an outcome.
3. Three scores stay separate: judgment confidence, induced-rule rank, outcome uncertainty. No surface
   collapses them into one badge.
4. Allowed / likely / already-scheduled stay distinct. A rule permitting escalation is not a prediction; a
   calendar appointment is not a predicted completion.
5. A working scenario rebases and names when its inputs changed (ADR 0080). An **issued forecast** is
   immutable and reopenable: pinned cutoff, model version, runner version, judgments consumed. Later outcomes
   attach; nothing rebases or silently reruns.
6. `unknown` is a typed abstention with a reason — never zero, never a missing row.
7. The baseline is always reported beside the model, on the same issue dates, win or lose.

## §2 Records

```
ForecastSpec   target, horizon, outcome partition, allowed features,
               minimum data (cases, observed horizon), objective
ForecastRun    spec_ref, as_known_at (cutoff), subject_scope (digest),
               candidate_ref + model_version, runner_version,
               judgments (digest + question version each), split_manifest,
               result | abstention   (typed; never both, never neither)
ForecastReview run_ref, observed_at, outcome per subject, source_ref
```

- The question is always about the window after the cutoff: *a case is open now; will it have completed one
  horizon from now?* It is never about the window after the case started.
- The history that answers it is the case's **comparable cases**: past cases that were themselves still open at
  the same age, and whose horizon from that age has closed. A case stuck for weeks is compared with cases that
  lasted weeks. A quick ending enters the history when its window closes, as a slow one does; counted at once, it
  would fill the recent history with quick endings.
- `result` per subject: its age, its comparable cases by how each stood, and a probability by the horizon, plus the
  mean probability and the fewest cases behind any of them. A subject with fewer comparable cases than the spec's
  minimum has its own `insufficient_history` in that list instead; when no subject has enough, the run abstains.
  An interval only where a calibration run earned its coverage: until then an issued run carries none, and the
  backtest computes the candidate interval from the run's counts to measure it. `abstention`: reason
  (`:insufficient_history`, `:feature_unavailable`, `:judgment_missing`, `:out_of_model`), and the fallback
  actually used.
- Every `ForecastRun` stores the **rule program** it ran (the guards and the estimator they select), so the
  receipt can say which rule fired, on what evidence, under which assumptions.
- The subject is a **case**, not an instance. Only `execution_context: :live` instances count (none recorded is
  not live), and a superseded instance is one case with the instance that replaced it, from the first start.
- A case stands as `completed`, `errored` (the process answered "no" by design), `failed` (the engine gave up),
  `cancelled` or `still_open`. `completed` is the only success; the others are never merged into one count.
  `failed` can be retried, and no case settles before its window closes. A case whose replacement cannot be
  read is unknown: `not_observed` in a review, and counted apart from the history behind a rate.
- A run pins its subject scope as a digest over the as-known-at snapshot, so two runs over different corpora
  never compare as if they were the same question.

## §3 The induction seam

A forecast model is a `Space` in the existing kernel:

```
candidate := rule_program
rule_program := [{guard: [Predicate], then: estimator, else: fallback}]
estimator    := closed grid: {recent_rate(window), stratified_rate(dimension, smoothing),
                              survivor(horizon, log-rank-free step estimate)}
fallback     := recent-history baseline
```

- Guards are `ash_rules` IR predicates — exactly the three-valued semantics the rest of the platform uses;
  `unknown` is a first-class outcome of the guard and selects `else`, never "true".
- The estimator grid is argument-closed (window lengths, dimensions, smoothing constants), so the space stays
  bounded and the search stays exhaustive at small sizes — the Phase 1 property.
- `Scorer`: Brier score on the discovery split, with abstention cost counted as a distinct term (an abstention
  is not an error but is not free).
- Complexity: program length × estimator width, as in the kernel.
- The posterior ranks candidates for a person; it never multiplies the outcome probability.

## §4 Evaluation

- **Rolling origin.** For a set of issue dates, build the as-known-at snapshot, run every candidate, then
  attach what happened. Fit and selection use earlier information only.
- **One question, one score.** `Backtest` (issued runs) and `HistoryBacktest` (the log, nothing written) predict
  with `Runner.predict/2` and score with `Backtest.score/2`: how each case stood one horizon after the cutoff. A
  test runs both over one log and requires the same numbers.
- **Four contenders per date:** (1) recent-history baseline — always shown; (2) the induced rule model;
  (3) the small statistical challenger (smoothed stratified rate / step-wise survival), whose job is to test
  whether symbolic complexity buys anything; (4) **persistence** — the previous observation of the same
  definition, which was the missing comparator.
- **Persistence is a contender, not a footnote.** A pilot on a real time-series corpus set the lesson:
  forty-five guards beat a seven-window rate, and every one of them lost to the previous observation and to
  a constant discovery rate. A baseline chosen for convenience will manufacture wins for a search, so the
  previous observation is now in the table beside it, and a prior case only feeds a later one when its own
  window had closed by the later case's start (no held-out label leaks backwards).
- **Metrics:** Brier, log loss, calibration slope/intercept on the calibration split, interval coverage and
  width, abstention rate. A range without an earned coverage claim carries no percentage label.
- **Corpora:** discovery (optimise) → calibration → test → audit, via `Splits`; one case's snapshots never
  cross the boundary; the audit sample stays random and untouched by any queue ordering. That rule is about
  split corpora (`Induce.search`, `Compare`), where each case appears once, from its start. At a rolling-origin
  cutoff an old open case is also a comparable case for younger ones: it did reach their age and did not
  complete, and leaving it out would count only the cases that ended.
- **Power:** a small test split cannot certify a small error rate; any statement about rare harm names its
  sample size.

## §5 Slices

**F1 — the baseline forecast, recorded.** `ForecastSpec`/`ForecastRun`/`ForecastReview` on the platform base;
a baseline-only runner over `ash_bpmn` instance history for one defined question: *will this credentialing
case reach a terminal success within 7 days?* with partitions `completed` / `errored` / `failed` / `cancelled` /
`still open at day 7` (§2), and `stopped being observed` = abstention, not negative. Rolling-origin harness over
frozen cutoffs.
*Pass bar on fixtures (L0, the mechanism):* a replay over N frozen cutoffs produces one pinned run per cutoff,
reviews attach the observed outcomes, every run reports the baseline's point estimate and its sample size (or an
abstention with its reason), and re-running the same cutoff reproduces the same run digests.
*Pass bar on recorded history (the evidence):* the same replay over one named corpus of recorded live cases
scores at least **4 cutoffs**, each with at least **20 comparable settled cases** behind every probability it
scores, and each at least one horizon after the one before. `Backtest` and `HistoryBacktest` report this as `summary.evidence`; a replay in which every run abstains is correct
and does not meet it. Meeting it says F1 has something to measure, not that the baseline is any good. No F1–F3
number is a claim about recorded work until it is met.
*Built 2026-12-12:* `AshEnterprise.Forecast.{ForecastSpec, ForecastRun, ForecastReview}` on the platform base
(runs and reviews have no update or destroy action), `Runner` (as-known-at snapshot from `ash_bpmn` events, the
recent-history baseline with its sample size, typed abstentions, run and review digests) and `Backtest`
(rolling-origin replay with Brier, interval coverage and abstention rate). Pass bar met on fixtures: open
subjects and knowable history are separated by the cutoff; an empty or thin history abstains instead of
answering; the same cutoff over the same data reproduces the digest while a later cutoff does not; a review is
refused before the window closes; the replay's summary carries the baseline's Brier and the candidate interval's
coverage fraction. **The recorded-history bar is not met:** see "The real corpus" below.
*Amended 2026-12-12 (runner version 2):* what counts as a case, and how it ended, is `Cases`, read by the runner,
the review, F2's corpus and the history backtest alike. Version 1 counted instances of every execution context, counted a superseded
instance as a failure and its replacement as a second case, merged four endings into `terminated`, and put an
unearned 95% interval on the run.
*Amended 2026-12-13 (runner version 3, baseline version 2):* the rate is taken over comparable cases (§2) and every
label is measured from the cutoff. Version 2 measured "completed within 7 days of **starting**" and gave it to open
cases of any age; its review then scored the 7 days after the cutoff, and `HistoryBacktest` the 7 days after the
start, so the two backtests answered different questions. Runs issued by versions 1 and 2 stay as they were issued.
*Kill:* any forecast read by a serving path or a policy check; any unknown coded as zero; any review that
rewrites a run.

**F2 — the induction seam.** `ForecastRuleSpace` + scorer over the discovery split; the kernel searches
rule programs; the winner is filed as a proposal (`:induction_proposal` queue kind) for a person.
*Pass bar (L1):* on synthetic logs with a planted guard (e.g. cases with a missing document resolve slower),
the search recovers the guard and its estimator on held-out synthetic cutoffs, beating the baseline on Brier;
the baseline remains in the report.
*Kill:* an induced guard reading `unknown` as true; a claim made on the discovery split.
*Built 2026-12-12:* `RuleSpace` (guards as three-valued `ash_rules` `:has` predicates over start-time features —
`trigger_depth`, `has_parent`, `definition_key` — evaluated by `AshRules.Evaluator.Set` against a schema that
declares every feature `missing: :unknown`; the estimator is the Laplace-smoothed stratum rate with the overall
rate as fallback, leave-one-out on the discovery split), `RuleScorer` (Brier), `RuleProposer` (the closed
vocabulary: observed values only, singles then unordered pairs over different features) and `Induce` (corpus at
a cutoff, discovery/held-out split by start time). Pass bar met on a synthetic log: the planted guard is
recovered as a `:has` predicate on `trigger_depth`, the held-out Brier beats the baseline's (0.1625 against
0.25), the baseline is reported beside it, the same seed reproduces the same guard and numbers, a corpus too
thin to split is refused, and the vocabulary cannot name a value nobody recorded. No writes: the report is a
ranking.

**F3 — the statistical challenger and metric discipline.** The pure-Elixir challenger + the full metric table;
the interval claim path through calibration.
*Pass bar (L1→L2):* on the frozen test split the report states, per contender, Brier, coverage, width and
abstention; a coverage claim is refused until the calibration run earns it (the existing verifier refuses).
*Kill:* a percentage label on an unearned range; a metric definition changed mid-comparison.
*Built 2026-12-12:* `Challenger` (a Laplace-smoothed rate per definition, no guard and no search — its only job
is "does symbolic complexity buy anything?"), `Compare` (the three-contender table on one split: Brier, log
loss, per-stratum interval width and coverage, abstentions; the baseline always present) and `Claim` (a
percentage exists only when an empirical coverage check over at least twenty reviewed runs supports the nominal
level, with a named refusal otherwise). Pass bar met on a synthetic split: all three contenders reported with
their metrics, the planted guard's induced Brier beats the baseline's, the challenger with one definition in the
corpus is exactly the baseline (no hidden dimension), and `Claim.label/1` returns `nil` below the minimum
sample or on coverage materially below nominal, `"95%"` only when earned. ADR 0098 flips to accepted with
this slice: the records, the runner, the comparison and the claim discipline it decided now all exist.

**F4 — roll-forward (later, gated).** A closed temporal rule language (`if` three-valued guard, `then` typed
effect + time offset + unknown policy), a runner advancing a virtual clock over the R1 twin only, per-event
receipts, and the divergence test: two programs that fit the past but diverge by Thursday remain visible as
disagreement branches, never averaged.
*Gate:* F2 and F3 green, and a named caller whose question genuinely needs a path (shared queues/calendars),
not a single-case success probability.

**The real corpus (2026-12-12).** `HistoryBacktest` and `mix ash_enterprise.forecast_backtest` walk the
tenant's own log: at each cutoff the baseline's snapshot and prediction read events at or before it, the
induced guard is chosen over the cases comparable at the median open age and its rates are fitted at each open
case's own age, and labels come from how the open cases stood one horizon after the cutoff — a cutoff whose window
has not closed by the observation instant labels nothing, and is never counted as a failure. With no window given, the cutoffs walk the span the tenant actually recorded.

Pointing it at the seeded clinic tenant did two things. It found a defect the fixtures had masked:
`ash_bpmn` writes the subject's module through `to_string/1`, so a real instance carries
`"Elixir.AshEnterprise.Credentialing.Credential"` while every forecast reader filtered on the bare name — a
production forecast would have silently seen zero history. `Cases.subject_types/1` now yields both forms,
the runner, the seam and the backtest all read the log through it, and a regression test stores an instance under the
prefixed name. And it reported the honest state of this environment: the demo's history spans about
thirteen seconds, so the only derived cutoff has no closed-window case behind it and the baseline abstains
(`:insufficient_history`) rather than printing a Brier score; the one subject whose outcome later became
knowable was counted, not dropped.

That walk scored no cutoff, so it does not meet F1's recorded-history bar (four separate cutoffs, each over
twenty settled cases); the task now prints that verdict itself.

The consequence for sequencing is unchanged and now measured: a Brier or coverage number needs a corpus
with weeks behind the cutoff. F4 stays gated; the next useful corpus is wherever this application runs long
enough to accumulate one.

**The weekly schedule (2026-12-13).** `Schedule` and `ScheduleWorker` issue the baseline for every active question of
every organization at Monday's cutoff, and review each run when its window has closed (ADR 0098, the second
amendment of that date). An organization that keeps its questions therefore collects the reviewed runs a coverage
claim needs. `mix ash_enterprise.demo` now seeds one question with eighty days of **synthetic** history
(`Forecast.DemoData`). A backtest over it measures how that history was written, so it does not meet the
recorded-history bar.

## §6 Placement

All three records, the runner and the harness start in the host (`AshEnterprise.Forecast`), because the
corpus is the host's history and no second host needs the abstract concern yet (ADR 0070). The parts that are
general — a forecast-rule vocabulary and a rolling-origin harness — are extracted only when a second host or
package needs them, with the same evidence bar as `ash_induction`'s extraction. External engines are offline
challengers, never dependencies; if one is adopted for a benchmark it gets a `docs/BLEEDING-EDGE.md` row like
any other pin.

## §7 What this programme does not do

- It does not claim causality, and it does not simulate interventions.
- It does not advance a clock in v1.
- It does not replace the random audit sample or reorder an interview (ADR 0076).
- It does not fold `unknown` into a probability or a pass.
- It does not let a model choose its own evaluator, corpus or permission envelope.
- It does not build a UI; the forecast lens consumes these records.
