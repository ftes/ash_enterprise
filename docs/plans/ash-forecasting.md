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
- **The contenders.** (1) recent-history baseline — always shown; (2) the induced rule model;
  (3) the small statistical challenger (smoothed stratified rate / step-wise survival), whose job is to test
  whether symbolic complexity buys anything; (4) **persistence** — the previous observation of the same
  definition, which was the missing comparator; (5) the **same step** — the baseline over only the past cases that
  had also finished the same step last. `HistoryBacktest` scores 1, 2 and 5 and `Compare` 1 to 4: it asks about cases
  that have just started, which have finished no step.
- **A contender that answers fewer cases is compared on the cases it answered.** The same-step rate rests on less
  history, so it leaves more open cases without an answer. It is reported beside the baseline's score over exactly
  those cases, with the number it left out and its own evidence verdict.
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

**The same-step contender (2026-12-13).** How long a case has been open does not say how far it has got, so
`HistoryBacktest` now also scores the baseline over the past cases that had finished the same step last, as known at
the cutoff (`Cases.last_step/2`). It is a contender in the backtest only: issued runs and their model are unchanged.
Nothing is known yet about whether it helps on recorded work, because no corpus here meets F1's bar. Over a log that
records no steps, such as the demo's registration checks, it is the baseline itself.

The consequence for sequencing is unchanged and now measured: a Brier or coverage number needs a corpus
with weeks behind the cutoff. F4 stays gated; the next useful corpus is wherever this application runs long
enough to accumulate one.

**The weekly schedule (2026-12-13).** `Schedule` and `ScheduleWorker` issue the baseline for every active question of
every organization at Monday's cutoff, and review each run when its window has closed (ADR 0098, the second
amendment of that date). An organization that keeps its questions therefore collects the reviewed runs a coverage
claim needs. `mix ash_enterprise.demo` now seeds one question with eighty days of **synthetic** history
(`Forecast.DemoData`). A backtest over it measures how that history was written, so it does not meet the
recorded-history bar.

**A second host's corpus, and a null result (2026-12-13).** A private deployment's health vertical (a
different host, a different subject, a different timescale) ran the same discipline on one person's recorded
continuous-glucose series: 243 half-day windows (about four months), a chronological 65/35 split (157
discovery, 86 held out), the question and the bar written down before the run. The bar was this plan's, now
`AshInduction.Contest.verdict/3`: beat the constant rate **and** the previous window's outcome by at least five
percent relative Brier, on at least sixty held-out windows. It ran once, with no tuning.

| Question (12-hour window) | positive rate | constant | persistence | induced | Verdict |
|---|---|---|---|---|---|
| time in range at least 70% | 0.597 | 0.244 | 0.419 | 0.245 | no claim: loses to the constant rate |
| any reading below 70 mg/dL | 0.267 | 0.268 | 0.454 | 0.258 | no claim: beats both, by 3.5%, short of 5% |

What it taught, in order of weight:

1. **The honest result is a null, and the system said so.** A closed vocabulary of start-of-window history
   guards (previous-day mean, time in range, minimum, insulin, carbohydrate, time of day) does not beat a
   constant rate for this person on either question. The time-in-range guard buys nothing; the low-glucose
   guard buys 3.5%, which is below the bar fixed in advance, and was not chased afterwards.
2. **Persistence is not a safe weak baseline.** It lost to the constant rate on both questions (0.419, 0.454):
   low-glucose events alternate from window to window, so "the same as last time" is anti-correlated. The
   first pilot on a smaller corpus found forty-five guards that beat a seven-window recent-history rate and
   every one lost to a constant rate. The baseline is the strongest *trivial* comparator, never the
   convenient one, which is why `Forecast.Compare` carries persistence as a named contender.
3. **The comparison is shared, not copied.** Both hosts score through `AshInduction.Contest` (ADR 0070's
   second use). One behaviour was decided on the way: an abstained case is counted and reported and does not
   enter the Brier average; `Compare` previously scored persistence's abstentions at the overall rate.
4. **What would be a fair next question** needs features this corpus did not project (insulin on board, the
   pump's device status, sleep and exercise markers), stated as a new question with its own bar before it is
   run. More guard families on the same features is exploration, not evidence, once a held-out slice has
   been read.

The data stays in the private deployment; nothing here is a reading, a person or a number about one beyond the
aggregate scores above.

**Pre-registration: the next question on that corpus (2026-12-13, written before anything runs).** The null
result above used up its held-out slice: it was read twice. A new claim therefore needs windows nobody has
scored, which means *prospective* windows - the model is frozen now and scored on windows that arrive after it.
This section is the registration. It is committed before the model is fitted, and it changes only by a new dated
section, never by an edit.

*The question.* Will this 12-hour window contain a glucose reading below 70 mg/dL? (`any_low70`, the only
direction that came near the bar.) Windows are the same fixed 12-hour slices; a window with fewer than 60
readings is not kept and does not count toward any total.

*The model, frozen.* The existing closed vocabulary of start-of-window guards, plus **one** added feature:
insulin on board at the window's start, the sum over insulin events in the preceding four hours of
`units x (1 - elapsed/4h)`, from the recorded insulin events only (no pump status, no sleep or exercise
markers - none are projected, and adding features after a look is not allowed). Fitted once, on every kept
window that closed before **2026-12-14 00:00 UTC**; the fitted guard and its digest are recorded before the
first prospective window opens. No refit, no retuning, no second guard family, for the life of this
registration. A different model is a different registration.

*The comparators.* The constant discovery rate and the previous window's outcome (persistence), both fixed at
the same moment. Contest scores them identically (`AshInduction.Contest`); abstentions drop out of Brier and
are reported.

*The data.* Only windows opening at or after 2026-12-14 00:00 UTC, in the order they close. The sync must be
current before the first one counts; a gap in the source pauses the count, it does not reset it, and a
window the source could not fill is dropped, never imputed.

*Why two stages.* Sixty held-out windows is a floor for stability, not a measure of power. For a 12-hour
window the outcome is rare (about 27%), the guard and the constant rate differ in a few cases, and five
percent of a 0.27 Brier is 0.013. [INFERENCE: with a per-window paired-error spread of 0.1 to 0.15, an
effect that size needs roughly 400 to 1,000 windows to tell from noise, which is seven months to
sixteen.] Sixty windows cannot confirm a five percent effect; it can only show that there is nothing
there. So:

1. **Stage 1, at 60 prospective windows (about 30 days).** A *futility* look only. The registration continues
   iff the induced model's Brier is below **both** comparators' (any margin). Otherwise it stops and the
   null is recorded. **No claim is possible at Stage 1**, however good the numbers; a pass means only that
   the experiment is worth finishing.
2. **Stage 2, at 300 prospective windows (about five months).** The confirmatory test, and the only place a
   claim can be made. Two conditions, both required: `Contest.verdict/3` with both comparators,
   `min_relative: 0.05`, `min_cases: 300`; **and** the per-window Brier difference against the *better*
   comparator has a 95% paired-bootstrap interval (10,000 resamples, fixed seed) that lies wholly on the
   induced model's side of zero. `Contest.verdict/3` compares point estimates, so on its own a five percent
   observed gain at 300 windows is well inside noise; the interval is what makes the claim a claim. The
   interval is built into `AshInduction.Contest` before Stage 2 is read, and not before Stage 1 (which makes
   no claim). Short of either condition, no claim, and no relaxing the bar afterwards. A report carries its
   stage and its window count.

   This is deliberately conservative: by the estimate above, 300 windows has roughly even odds of
   detecting a *true* five percent effect, so a real but small effect can end here as "no claim". That is
   accepted - a registered false negative is cheaper than a claimed false positive on a person's glucose
   - and the way to resolve it is a *later* registration with more windows, not a lower bar.

*Kill conditions.* The registration stops, and records why, if: the fitted model is refitted or its guard
changes; a feature is added; a window is scored before its close; or the source is replaced by another
person's or another sensor's series. Nothing here reads, prints or stores a reading outside the private
deployment; this section contains no data.

*What is not on offer.* A shorter window (six hours doubles the windows per day but they overlap in
information and are not independent, so the count would lie about its own evidence); a second person's data
(none exists in the deployment); and older pump history from the Tandem source, which would be unread but
backward in time and unverified - if it proves retrievable it is a *separate* registration with its own
train-later, test-earlier caveat, not a way to shorten this one.

**Amendment 1 to the pre-registration (2026-12-13, before the model was fitted).** Checking how the freeze
would be run found a flaw in the registration above, in my own wording: it fits on every window that closed
before 2026-12-14 00:00 UTC *and* records the fit before the first prospective window opens. The last window
that can be in the fit (12:00 to 24:00) closes exactly at that cutoff, so a fit that includes it cannot be
recorded before the next window opens. The two clauses cannot both be followed. This section replaces the
second one; nothing else in the registration changes, and no model has been fitted, so no outcome has
informed this choice.

*The rule.* The fit uses windows that **closed before the cutoff** (2026-12-14 00:00 UTC). The freeze is
recorded after the sync is current to the cutoff, and the record carries `scoring_from`: the first
12-hour boundary at or after the moment it was recorded. **Only windows opening at or after `scoring_from`
are scored.** Windows that open between the cutoff and `scoring_from` are neither fitted nor scored; they
are reported as excluded, and their outcomes are still used as persistence's "previous window" for the
window after them, because that outcome is known when that window opens. The freeze record is committed
with its digest before `scoring_from`, so it precedes the opening of every scored window.

*What it costs.* One or two windows. *What it protects:* the frozen model is fixed before any window it is
scored on has opened, not merely before that window's outcome.

*Also fixed here.* The sync that feeds this is not running continuously on the host: the scheduler that
would drive it is part of the application, which is not left running. Catch-up is by a person running the
ingest task; the source retains the series, so a late sync loses nothing, and a window is scored when its
data is complete, never imputed. A sync outage therefore delays scoring and never shortens a window.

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
