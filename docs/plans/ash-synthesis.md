# The Ash Synthesis programme

**Status: Proposed (2026-12-09) — planning draft; supersedes and subsumes the induction programme's Phases 2+, see [docs/plans/ash-induction.md](ash-induction.md).**

- **Related:** [ADR 0096](../adr/0096-symbolic-induction-produces-proposals.md) (symbolic induction produces
  proposals; the kernel and the red lines), [ADR 0047](../adr/0047-learning-produces-proposals.md) (learning
  produces proposals; the activating human is the author of record),
  [ADR 0079](../adr/0079-a-proposal-is-fenced-checked-and-remembered.md) (a proposal is fenced, checked and
  remembered), [ADR 0041](../adr/0041-thresholds-are-dmn-earned-by-calibration.md) (thresholds are DMN, earned
  by calibration), [ADR 0038](../adr/0038-models-observe-declarations-decide.md) (models observe; declarations
  decide), [ADR 0076](../adr/0076-what-to-ask-is-what-a-requirement-cannot-yet-decide.md) (what to ask is what
  a requirement cannot yet decide), [ADR 0077](../adr/0077-a-candidate-is-judged-against-recorded-history.md)
  (a candidate is judged against recorded history), [ADR 0058](../adr/0058-agent-quality-and-releases.md)
  (agent quality and releases), [ADR 0043](../adr/0043-automation-authority-is-a-grant.md) (automation
  authority is a grant), [ADR 0045](../adr/0045-system-one-in-tooling-is-advisory.md) (tooling is advisory),
  [ADR 0062](../adr/0062-planning-proposes-declarations-and-people-commit.md) (planning proposes; people
  commit), [ADR 0080](../adr/0080-what-if-is-a-scenario-on-the-simulation-twin.md) (what-if is a scenario on
  the twin), [ADR 0082](../adr/0082-an-effect-is-an-edit-set.md) (an effect is an edit set),
  [ADR 0070](../adr/0070-upstream-first-placement.md) (upstream-first placement),
  [thesis 8](../manifesto/08-models-observe-declarations-decide.md) as amended 2026-12-08.

An external research brief received 2026-12-09 proposes "Ash Synthesis": a large programme of symbolic program
synthesis for this ecosystem, with a problem contract, five behaviours, an assurance ladder, durable OTP search,
three applications and DreamCoder-style abstraction. This document is the review the brief is put to before any
of it is built. Every claim about our own state is verified against the tree on 2026-12-09, programme PR
[#326](https://github.com/lukegalea/ash_enterprise/pull/326) on branch `ci/ash-induction` (Phase 1 landed
there; the kernel ADR was renumbered 0087 → 0096 on that branch when ADRs 0088–0095 landed on `main`). The verdict up front: **the brief's engine is our engine** — it proposes
to build, at programme scale, a kernel this repository already shipped — and its genuine additions are three
host-side capabilities and one consumer, all of which fit inside the fences ADR 0096 already drew. One of its
factual premises about our state is wrong, and §1.7 records it.

## §1 What we already built that the brief rediscovers

### §1.1 The kernel

`ash_induction` — its own repository now (lukegalea/ash_induction, extracted 2026-12-11 from the in-repo
package in its own repository; zero runtime dependencies, zero database
`lib/ash_induction/{space,proposer,scorer,search,posterior,bongard,candidate_result}.ex`):

- `AshInduction.Space` — one per target IR: `root/1`, `canonical_key/1`, `valid?/2`, `evaluate/3`,
  `complexity/2` (a non-negative lower bound that makes pruning sound).
- `AshInduction.Proposer` — bounded, pure, rng-threaded; a crash is recorded in `crashed_proposers` and the
  search continues.
- `AshInduction.Scorer` — non-negative per-case costs, zero is exact; an optional structural distance feeds a
  second island.
- `AshInduction.Search` — execution-guided evolutionary search, deterministic in `seed` and options and
  identical across `concurrency`; bounded by generation counts and an evaluation budget, **never wall clocks**;
  complexity branch-and-bound across three islands; proposer crash isolation.
- `AshInduction.Posterior` — log-sum-exp Boltzmann over the ranked top-k plus a synthetic out-of-model entry;
  `predict_distribution/3` routes broken candidates to out-of-model; `disagreement_entropy/1` orders a review
  queue. `calibrated?` is always `false` (`ash_induction`'s usage-rules.md).
- `AshInduction.Bongard` — three-valued separator search mirroring `AshRules.Evaluator.Set` exactly: strict
  `===`, absence by the schema's `missing`, clause-order short-circuiting, a chance-level dummy so
  unseparable cohorts hand their mass to out-of-model.

This is ADR 0096's Decision 1, built. The brief's "synthesis engine" section describes this kernel: bounded
search over a closed vocabulary, candidates as data, the IR's own checker as the sandbox, an explicit
none-of-the-above share, determinism as a property of record. None of it is new here.

### §1.2 Gate 0, the split discipline

- Host interim: `AshEnterprise.SystemOne.Splits` (`lib/ash_enterprise/system_one/splits.ex`) — `assign_split/2`
  (salted SHA-256, never draws `:audit`), `split_digest/1`, `verify_disjoint/2`, `partition_eval_pairs/2`
  (legacy passthrough, mixed-annotation and collision refusals, a manifest with counts and hashes),
  `verify_calibration_run/2`. Enforced at `SystemOne.CalibrationInput` (manifest rides in `run_attrs` under
  `metrics["splits"]`, never in `pass_bar`, which the package verifier compares numerically) and at
  `SystemOne.BandTablePublication` (`{:error, {:not_verified, findings}}`).
- Upstream, native since S1-108/S1-114: `AshMdm.Tuning.Split` (`deps/ash_mdm/lib/ash_mdm/tuning/split.ex`) —
  `side/2`, `split/2`, `describe/2`, `measure/2`; seed `ash_mdm.tuning.split.v1`, 30 % held-out default, a
  ten-verdict minimum. The MDM proposal path tunes on the tune set and reports lift on the held-out set.

The brief's "protected held-out evaluation" and "corpora separation" are this, already doctrine (ADR 0041's
four disjoint splits) and already code.

### §1.3 Phase 0 — the `ash_rules` separator (built)

`AshEnterprise.Induction.RulesSeparator` (`lib/ash_enterprise/induction/rules_separator.ex`):
`explain_cohort/5` validates facts through `AshRules.Facts.prepare/2`, searches, compiles surviving separators
into `AshRules.Ir.Predicate`s, validates them with `AshRules.Evaluator.Set.compile/2` (uncompilable candidates
dropped and counted), and returns IR predicates, compiled set plans, kernel counts and the posterior;
`verify_parity/5` counts both cohorts with the evaluator's own membership. Proof:
`test/ash_enterprise/induction/rules_separator_test.exs` — planted `:has`, `:neg`-under-`:no_fact`,
two-predicate and unknown-absence cohorts recovered with exact partition parity. Roadmap `q60`.

### §1.4 Phase 1 — `ash_mdm` (built 2026-12-09, branch `ci/ash-induction`)

- `AshEnterprise.Induction.MappingOps.propose_field_op/2`
  (`lib/ash_enterprise/induction/mapping_ops.ex`): the argument-closed operator grid (identity, trim,
  collapse_whitespace, fold_accents, case down/up, parse_decimal, parse_date none/mdy/dmy) searched per target
  field over recorded `{source, target}` pairs; every candidate evaluated through `AshMdm.Mapping.Evaluator.run/3`
  itself — what ranks is what would run. The out-of-model share is earned definitionally: only an exact fit
  takes probability mass, so a field no operator reaches reads `unknown_share == 1.0`.
- `MappingOps.file_proposal/3` (`mapping_ops.ex:151`): files the search onto the mapping's proposal provenance
  — `Mdm.MappingProposal`, stage `:deterministic_only` (constraint at
  `lib/ash_enterprise/mdm/mapping_proposal.ex:39`), the same row an LLM proposal lands on. Activation,
  editing and rejection stay with a person; greenmask replaces the raw output in production copies like every
  proposer's.
- The match-rule search. Until 2026-12-14 a host module tried a fixed family of variants (drop a rule, retune) and
  ranked them on the held-out split. It is now `AshMdm.Induction` in the package: edits over whole rule sets,
  including rules nobody wrote, chosen on the tune side only, with the held-out side read once.

### §1.5 The proposal machinery, the ledger and calibration

- ADR 0079's three axes (check / freshness / disposition), `human_only` approve–apply, the apply recheck and
  the remembered rejection (`source_key`, `suppressed`, `reconsider`) are specified and their first consumer
  (`AshPlanning.Fragment.Candidate`) built; four proposal state machines exist today
  (`SystemOne.FilterProposal`, `SystemOne.QuestionProposal`, `Mdm.MatchCandidate`, `Planning.Candidate`).
- The judgment ledger: `SystemOne.Judgment` (`lib/ash_enterprise/system_one/judgment.ex`, replay-safe create,
  record hash, cache key), person-only verdicts `SystemOne.HumanVerdict`
  (`lib/ash_enterprise/system_one/human_verdict.ex`), steward verdicts in `ash_mdm`, `PolicyOverride` in
  `ash_compliance`. ADR 0038's observe → band → admit path is built (ADR index correction of 2026-10-23).
- Calibration and publication: `SystemOne.CalibrationRun`, `SystemOne.BandTableCertification`,
  `SystemOne.BandTablePublication` (`lib/ash_enterprise/system_one/{calibration_run,band_table_certification,
  band_table_publication}.ex`) — a band table publishes only on a person's certification of a compliant run
  (ADR 0041, built per the same correction).

### §1.6 The handoff the brief's second application needs

`docs/plans/ash-induction.md` §7 already specifies the external-consumer contract: the kernel as a git
dependency, one `Space` per consumer IR (law detectors, judge prompt variants, CI-failure clusters), proposers
mining recorded outcomes, Gate 0 before tuning anything, the posterior advisory, deterministic lineage. The
brief's coding harness is that consumer, not a new programme.

### §1.7 The brief's stale premise

The brief describes our System One doctrine as "accepted, not built". That was the files' status line on
2026-09-28 and it is no longer the state. `docs/adr/README.md` carries the dated corrections: the 2026-10-23
correction says 0038–0047 are partly built — the observation ledger, banding, band tables with certification,
person-only verdicts, the advisory standards review — and the 2026-12-08 correction says 0047's statistical
learner (`AshMdm.Tuning`, and the replay that is now `AshMdm.Learning`) landed on 2026-11-19 with the split discipline enforced in code.
Thesis 8's file carries the 2026-12-08 amendment naming the induction rung. A programme plan written against
the stale premise would re-plan things that exist and mis-size what remains.

### §1.8 What the brief adds that is genuinely new

1. **A named problem contract** for a synthesis run — the fields a caller must state before a search starts
   (§2). We have the pieces; we have not named the contract.
2. **The feasibility-gates-not-penalties rule** as explicit doctrine (§4) — a verifier failure refuses, never
   merely costs. Our code already behaves this way; the doctrine sentence is worth adopting.
3. **Durable, checkpointed search** — a run that survives a restart (§5). New host-side orchestration; no
   kernel change.
4. **Counterexample-driven acquisition** — recording, per candidate, the example that refutes it, and letting
   refutations drive what is asked next (§6, §7). New, small, and fenced by ADR 0076 and the red lines.
5. **Library learning over a solution corpus** — abstraction mechanisms that mine recorded successful
   candidates for reusable pieces (§7). Gated on corpora that mostly do not exist yet; one place
   (mapping-operator corpora) exists today.
6. **The first external consumer** — a coding harness running the kernel against its own IRs (§6 B). The
   handoff exists (§1.6); the consumer does not.

## §2 The synthesis problem contract, adapted

The brief defines a synthesis problem as a record with fields for the language, the examples, the assurance
target, the budget and the acquisition policy. We accept the contract and re-type every field onto what is
already declared. A synthesis run here is admitted only with all of:

| Field | We accept | Already declared elsewhere |
|---|---|---|
| `ir` | the closed target IR, naming its `Space` | ADR 0096 Decision 2 (closed IRs only); `AshInduction.Space` |
| `evidence` | recorded observations only — pairs, verdicts, cohorts — each row split-tagged | ADR 0040 (record, don't recompute); `SystemOne.Judgment`, `StewardVerdict` |
| `splits` | the split manifest the run was earned against | `AshEnterprise.SystemOne.Splits`; `AshMdm.Tuning.Split` |
| `budget` | `seed`, `max_generations`, `max_evaluations` | `AshInduction.Search` options; wall-clock budgets refused |
| `objective` | a `Scorer` (non-negative, zero exact), optional structural distance, complexity | `AshInduction.Scorer`, `Space.complexity/2` |
| `assurance` | the pre-registered pass bar, the minimum held-out n, the target assurance level (§4) | ADR 0047 point 7 (research posture); `:minimum_held_out` in `AshMdm.Tuning.Split` |
| `authority` | who may file, approve, activate — never the search itself | ADR 0096 ("Does it consume ActorContext?"); ADR 0043; ADR 0079 transition table |
| `posterior` | display ordering with an out-of-model share | `AshInduction.Posterior`; `calibrated?` always `false` |

Fields already declared elsewhere are **referenced, not re-declared**: the authority envelope is ADR 0096's
(the kernel reads only its arguments; whoever invokes it fetched an authorized snapshot through ordinary Ash
actions; writes run the standard grant union with activation `human_only`); the split's seed and share are
`AshMdm.Tuning.Split.describe/2` and `Splits.assign_split/2` options, recorded on the proposal; the posterior's
honesty is the struct's own `calibrated?` field.

Fields the contract refuses: wall-clock or cost budgets (indeterminism of record); untagged corpora (a corpus
without its split manifest cannot support a claim); auto-adopt or auto-apply switches (ADR 0047 forecloses
them); open or string-generated grammars (closed IRs only — the IR's checker is the sandbox).

**The four records**, mapped onto what exists:

| Brief record | Ours | Verdict |
|---|---|---|
| Candidate | `AshInduction.CandidateResult` (kernel value: candidate, key, proposer, scores, generation); on filing, an ADR 0079 proposal row (`Mdm.MappingProposal` stage `:deterministic_only`) | exists |
| Evaluation | kernel run stats and `pair_scores`; held-out measurement `AshMdm.Tuning.Split.measure/2`; replay summary on the proposal; `SystemOne.CalibrationRun` for band claims | exists, per domain |
| Assurance | the split manifest (`partition_eval_pairs/2`, `Split.describe/2`) plus the person's certification (`BandTableCertification`) plus the pre-registered pass bar | exists in parts; no new record kind — the manifest and certification **are** the assurance record |
| Activation | ADR 0079's disposition axis: `approve`/`apply`, `human_only`, author of record per ADR 0047 | exists |

## §3 Behaviours

The brief specifies five behaviours — Language, Proposer, Verifier, Abstractor, Acquisition. Mapped:

| Brief behaviour | Ours | Disposition |
|---|---|---|
| Language (the DSL a program is written in) | the closed target IR itself, named by the `Space` (`AshRules.Ir`, mapping ops, decision-table rows, law detectors) | **exists** — no new behaviour, no new name |
| Verifier (checks a candidate) | the IR's own checker invoked from `Space.valid?/2` and `evaluate/3` (`AshRules.Evaluator.Set.compile/2`, `AshMdm.Mapping.Evaluator.run/3`, `AshDecisions.Verification.DecisionTable`) | **exists** — two brief behaviours are one of ours; the rename is rejected |
| Proposer | `AshInduction.Proposer` — bounded, pure, rng-threaded, crash-isolated | **exists**; the brief's proposer catalog idea is adopted as per-phase content (§8) |
| Abstractor (mines the corpus for reusable pieces) | **new**, but as a `Proposer` over recorded run history and ADR 0079 rejection memory — not a kernel change, not a new behaviour (§7) | adapt, gated |
| Acquisition (chooses what example to obtain next) | **new**, host-side and advisory only: ADR 0076 questions for what a requirement cannot yet decide, `disagreement_entropy/1` ordering the Phase-4 queue | adapt, fenced |

Rejected from the behaviour set: any sixth behaviour that "executes" candidates. The IR's evaluator is the
executor; a second runtime would be a second thing that runs rules, which is how the three-valued semantics
drift (`ash_induction`'s usage-rules.md requires Bongard to mirror the evaluator exactly — that discipline
generalizes: there is one evaluator per IR, and the search borrows it).

## §4 Assurance levels and the objective

**Adopt: feasibility gates, not penalties.** A candidate that fails its verifier is refused — counted and
dropped — never ranked with a cost for being invalid. The tree already behaves this way: `Space.valid?/2`
marks a candidate invalid and skips execution (`AshInduction.Search` counts `invalid`), `RulesSeparator`
drops uncompilable separators and counts them, `AshDecisions.Verification` refuses an overlapping table at
compile time rather than ranking it, and the kernel refuses a negative score outright
(`{:error, {:negative_score, _}}`). The doctrine sentence is worth stating because a penalty is the
attractive wrong answer: it lets an appealing score buy its way past unsoundness, and the bought candidate is
exactly the one a person is most likely to approve.

**The objective J(P)** maps onto two kernel devices, not a new one:

- the **`Scorer`** — non-negative per-case costs, zero exact, summed with `Space.complexity/2` into the total
  the islands prune on; this is the brief's objective up to weights (`fn_weight`, `fp_weight`,
  `unknown_weight`, `predicate_cost` in `AshInduction.Bongard` are the worked example);
- the **`Posterior`** — the ranking a person reads, with the out-of-model share answering the objective's
  "no program in P fits" mass.

What J(P) must never become here: a calibrated probability. `calibrated?` is `false` until a host earns
calibration on a disjoint held-out split through ADR 0041's path — a `SystemOne.CalibrationRun`, a person's
certification, a published band table — and ADR 0041's publish-time refusal is the proof the gate is real.
Probabilities stop at the band table; they never enter `ash_rules` evaluation or `ActorContext`.

**The assurance ladder** (the brief's levels, re-cut to ours):

| Level | Meaning | Earned by | Exists |
|---|---|---|---|
| L0 | advisory ordering for a person | the run itself, seed-cited | yes (`Posterior`, `advisory?: true` on every adapter result) |
| L1 | a held-out measurement | `AshMdm.Tuning.Split.measure/2` on the disjoint held-out split, manifest recorded | yes (Phase 1) |
| L2 | a certified calibration claim | `SystemOne.CalibrationRun` + `BandTableCertification` + publication verification (ADR 0041) | yes (System One path) |
| L3 | an activated declaration | ADR 0079 `approve`/`apply`, `human_only`, author of record | yes |

Every synthesis output stops at the level its evidence earned. A phase's pass bar names the level it targets
before the phase runs (ADR 0047 point 7).

## §5 OTP durable search

The brief wants long-running searches that survive restarts, with checkpoint records and a signal vocabulary.
The kernel stays process-free (`ash_induction`'s usage-rules.md: no long-lived processes, no wall clocks); the
durability lives in the host, as a research job.

**Adopt now:**

- **Checkpoint record shape** (a host research row, plain data): run id; target IR and its content digest;
  `seed` and full options; budget consumed and generations done; the frontier as canonical-key digests with
  best-so-far scores per island; the split manifest digest; status. Nothing else — the frontier is
  reconstructible from a seed, so the checkpoint is an audit artifact, not a hot cache.
- **Deterministic continuation**: resume is a new `AshInduction.search/5` call whose seed is derived as
  `f(seed, generation)` — the same derivation `Search` already uses per proposer. Reproduce-or-stop: a resumed
  run that disagrees with the checkpoint's recorded frontier is a kill, not a warning (§10).
- **Budget bounds**: generation counts and evaluation budgets only. The ADR 0038 table already rules where
  this runs — an offline optimiser job, research and development only, output a proposal, never serving.
- **Signals**: the host uses `Ash.Signals` (`lib/ash_enterprise/governance/ontology.ex`). Vocabulary:
  `synthesis_run_completed`, `synthesis_candidate_filed` — declared in a signal module per the ash:signals
  rules, emitted after the transaction, delivered by a **durable job**, never inline: an inline listener runs
  as a nested action inside the emitter's transaction, which is precisely where a search or any inference
  must never run. Signals are fire-and-forget; nothing reads a value back from a listener. The kernel itself
  stays signal-free — it has no side effects to notify.

**Later, gated:** frontier sharding across nodes, only when a real run exceeds one node's budget in a real
phase. **Rejected:** a supervised long-lived search process or GenServer-owned frontier — state must be
derivable from the checkpoint row, or the determinism guarantee (same seed and options, same result) is lost,
and with it the citation property every proposal relies on.

## §6 The three applications, resequenced

The brief sequences three applications from zero. We are not at zero: Application A is mostly built, and B's
contract is written.

**Application A — this host (ambiguity questions, counterexample records, protected held-out evaluation,
proposal filing).**

- Protected held-out evaluation: **built** — `AshMdm.Tuning.Split` (native), `AshEnterprise.SystemOne.Splits`
  (host interim with an upstream extraction row), enforced at `CalibrationInput` and `BandTablePublication`.
- Proposal filing: **built** — `MappingOps.file_proposal/3` onto `Mdm.MappingProposal`; the ADR 0079 lifecycle
  owns review, rejection, suppression.
- Ambiguity questions: **contract exists** — ADR 0076 (what to ask is what a requirement cannot yet decide,
  built in part) is the only legal route from "the search cannot decide this subject" to "ask a person"; the
  red line forbids injecting unasked predicates into an interview. The Phase-4 disagreement queue folds in
  here: `disagreement_entropy/1` orders the queue; queue membership is advisory metadata on a proposal; it
  never gates a compliance outcome and never reorders an interview.
- Counterexample records: **new, small** — a per-candidate refutation (the recorded example that defeats a
  ranked candidate) bound to the proposal's lineage and to ADR 0079's rejection memory, so a refuted
  candidate's `source_key` suppresses its re-proposal. Built only when a phase needs it (ticket 2); no new
  resource family — it rides the judgment ledger and the proposal axes.

**Application B — the coding harness.** Inherits, does not get built here: the kernel as a git dependency,
Gate 0, the assurance ladder, and the §7 handoff in `docs/plans/ash-induction.md`. The harness owns its own
IRs (law detectors, judge prompt variants, CI-failure clusters), its own corpora and its own Gate 0 splits;
its proposals enter the ADR 0058 gated-release flow, not this host's compliance lifecycle. This repository's
obligation to B is the handoff document and a cold-clone CI proof of the kernel — both exist.

**Application C — resolution.** `ash_mdm` ships resolution and survivorship
(`deps/ash_mdm/lib/ash_mdm/{resolution.ex,survivorship.ex}`); match-rule structure is already searched
(`AshMdm.Induction.Space`, **started 2026-12-14**: the match-rule half of S5, with a caller in this host, ADR
0054's addendum of that date; rules over two fields from the separator search and the reviewable walk followed
2026-12-16). The rest of a resolution Space (survivorship rules, merge policies) is sequenced
**after** decision tables and only on a named caller — the same brake the induction plan put on Phase 5. Phase 1's closure
stands: rules do not chain, and composition beyond one operator is a package change in `ash_mdm`, not a
host workaround.

## §7 The two abstraction mechanisms and the corpora separation

**Mechanism 1 — library learning over recorded candidates.** Adopt as a `Proposer`, not as a subsystem: a
bounded proposer that mines recorded successful candidates and ADR 0079's rejection memory for repeated
structure, and proposes the reusable piece as a new candidate. This is the induction plan's "sleep pass"
writ larger, and it inherits that phase's fence: **nothing trains on the live tree** — the input is recorded
run history and rejection memory, never a live scan. Gate: a solution corpus that exists. Today exactly one
qualifies — the mapping-operator corpora Phase 1 records. Decision-table and law corpora do not exist until
S2/S3 produce them. Until then the mechanism stays unbuilt (ADR 0070's brake: no option without a caller).

**Mechanism 2 — the recognition policy (DreamCoder-style amortized inference; the brief's "Lane 3").**
Reject now. A neural component in the kernel was considered and refused in ADR 0096 (Alternatives: no Nx, no
Bumblebee — the hot path is branchy symbolic search). A model-driven proposer remains possible later as a
`Proposer` implementation behind the same behaviour, outside the kernel, in ADR 0045 tooling territory — and
it would need the thing that does not exist yet (a solution corpus) plus a Gate 0 split of its own. Amortizing
proposal *generation* is a research tier, sequenced behind Mechanism 1 showing lift, and it never amortizes
*verification* — the IR's checker stays the only verifier regardless of what proposed the candidate.

**Corpora separation.** Gate 0 is already the doctrine, so the brief's requirement is satisfied by naming
corpora inside it: the **optimise** split is what learners and abstraction miners may touch; **calibration**
is what a claim is earned on; **test** stays held back; **audit** is drawn only by audit sampling
(`assign_split/2` never draws it). The abstraction-mining corpus is not a fifth split — it is a named subset
of optimise-side recorded results, with its digest recorded on anything it trained.


## §10 The placement ledger (2026-12-11)

The placement programme replaced the "wait for a second caller" posture
with the fact on the ground: other host applications already share the
surface with `ash_enterprise`, and duplicates were drifting (one host with
its own copy of `iron-laws.sh` and its own baseline, another without the
machinery at all). What is general moved to the package that owns the IR;
what is bound to a host's platform base or corpus stayed host-side.

| Piece | Now lives in | Extraction | Remaining exits |
|---|---|---|---|
| `Search`, `Posterior`, `Bongard`, the `Space`/`Proposer`/`Scorer` behaviours | `ash_induction` (own repo) | extracted 2026-12-11 | — |
| Split discipline | `ash_judgments` (`Calibration.Splits`) | extracted (host interim deleted) | — |
| `DmnTableSpace`, `Dmn.Proposers`, `Dmn.Scorer` | `ash_decisions` (`AshDecisions.Induction.Space`/`Proposers`/`Scorer`, #33) | extracted | — |
| `LawSpace`, `LawProposers`, `LawScorer` | `ash_agent_tools` (`Laws.Induction.Space`/`Proposers`/`Scorer`, #61) | extracted | — |
| `GateSpace` | `ash_enterprise/induction/gate_space.ex` | thin: the decision name, the projection | moves to `ash_agent_tools` when a second host runs the gate daemon with its own table |
| `GateOutcomes` (recorder, FEEL case builder, held-out measure) | `ash_enterprise` | corpus bound to the host's platform base | the cases-builder contract moves with the gate space above |
| `LawOutcomes` (recorder, split, held-out measure) | `ash_enterprise` | corpus bound | the split/measure pattern is the fragment candidate when a second host records its own outcomes |
| `GateCallOutcome`, `LawDetectorOutcome`, `InductionCheckpoint`, `LawProposal`, `GateProposal` | `ash_enterprise` (platform-base resources) | not extractable: rows live where the audit chain lives | every host writes its own; the shapes converge by convention |
| `Research` facade + `ResearchWorker` + `SleepWorker` + cron | `ash_enterprise` | Oban orchestration; the kernel is deliberately Oban-free | an optional Oban extension if two hosts want the scheduled pass |
| `iron-laws.sh` | per host (a host may keep its own copy) | host glue: paths, baselines, project laws | canonical template shipped from `ash_agent_tools` when the forks converge on one |

Adoption shape for any host: depend on `ash_induction` + `ash_decisions` +
`ash_agent_tools`, write its own outcome rows on its own platform base,
copy the ~100-line worker. The coding-harness handoff (§6 B) is the same
shape.

## §8 Phases and gates

The brief's Phase 0 ("build a synthesis kernel against a toy DSL") and most of its Phase 1 ("wire it to one
real domain with a held-out split") are behind us: the kernel is built, Gate 0 is enforced, and Phase 1 of the
induction programme landed on `ci/ash-induction` (2026-12-09). The phases below re-cut the remainder, each
with a pre-registered pass bar, kill criteria, and its assurance level.

- **S1 — counterexamples and the ambiguity loop (Application A).** Counterexample records on induction
  proposals; ambiguity questions routed through ADR 0076; the disagreement queue ordered by
  `disagreement_entropy/1`. *Pass bar (L0–L1):* on synthetic fixtures, a candidate refuted by a planted
  counterexample records the refutation, surfaces it to the reviewer, and suppresses re-proposal of the same
  `source_key`; entropy ordering puts the genuinely-ambiguous subject first without touching the random audit
  sample. *Kill:* any counterexample or queue membership reaching a serving path, or any unasked predicate
  entering an interview — the phase stops, not the kernel. *Built 2026-12-12: `InductionRefutation` (machine
  records, digests and case references only) and `Refutations` (key derivation, suppression reads) landed with
  the sleep pass; `Induction.Review` groups them per canonical key and `ReviewQueue`'s `:induction_proposal`
  kind surfaces a proposed detector or table with the refutations the recorded examples already defeated on
  its space; `Review.route_questions/2` intersects a disputed predicate with the questions the interviewed
  person's own blocked runs are already asking (ADR 0076) and reports the rest as `:unasked` — an undeclared
  predicate cannot reach an interview. `Disagreement.rank/4` orders by `disagreement_entropy/1` and is a pure
  read over a posterior; nothing it produces is stored, so the random audit sample is untouched by
  construction. Pass bar met on fixtures: refutation recorded and surfaced, the same key suppressed in a
  later search, entropy ordering puts the disputed case first.*
- **S2 — decision tables (`ash_decisions`).** Was induction Phase 2; subsumed unchanged. Rows as term tuples
  over the table's declared inputs, checked by `AshDecisions.Verification.DecisionTable` — an overlapping
  proposal is refused, not ranked (feasibility gate). *Pass bar (L1→L2):* a planted multi-column table
  recovered on synthetic inputs with zero overlap findings and the threshold claim earned through the existing
  calibration path. *Kill:* any overlap published, any `unknown` folded into a pass, any band claim without a
  certified run.
- **S3 — laws, Gate questions, and the first abstraction mining (`ash_agent_tools`).** Was induction Phase 3,
  plus Mechanism 1 behind its corpus gate. Detector kinds (`:line`, `:mount`, `:window`, `:file`) as the
  pattern space over recorded hit/miss histories; the sleep pass mines rejection memory and the hit ledger;
  law proposals enter the ADR 0058 gated-release flow. *Pass bar (L1):* a planted law recovered with
  precision ≥ 0.9 on held-out files; a compression proposal reduces the canonical-key count without score
  regression on the held-out split. *Kill:* any pattern mined from the live tree; any compression proposal
  that raises held-out error. *Built 2026-12-11 (first half): the corpus
  (`AshEnterprise.SystemOne.LawDetectorOutcome`, seeded from `scripts/iron-laws.baseline.json`), the
  Space/proposer/scorer family (`AshEnterprise.Induction.LawSpace` / `LawProposers` / `LawScorer`), the
  Gate 0 file split and the held-out measure (`LawOutcomes`), and the person-gated proposal
  (`AshEnterprise.SystemOne.LawProposal`, rendering the exact `extra_laws` landing snippets). Pass bar
  met on the synthetic fixture: planted family recovered at held-out precision 1.0 with zero false
  misses; a merge collapses canonical keys without held-out regression. The Gate-question and wake/sleep
  halves: *Built 2026-12-11. The gate-question Space mines the settled
  tool-call corpus (`AshEnterprise.SystemOne.GateCallOutcome`, split by
  session) over the pre-flight gate's own DMN table — the host's
  `priv/decisions/agent_gate_rules.dmn`, else the package seed — with
  `Dmn.Proposers` writing rules on exactly the recorded feature values the
  FEEL engine computed, `Dmn.Scorer` scoring a multi-output table on its
  `decision`, and a person-gated `GateProposal` rendering the mined table
  for the landing PR (which runs `AshAgentTools.Gate.verify/1`). The
  loader's fidelity losses on the seed's provenance descriptions are
  worked around by `GateOutcomes.mining_xml/1` (BLEEDING-EDGE §3) and the
  mining models round-trip cleanly, so the full byte-fidelity fence
  applies. Pass bar met on the synthetic fixture: the planted approval
  behavior recovered as a top-of-table rule, held-out precision 1.0, the
  table's own refuses untouched. The wake/sleep half is
  `AshEnterprise.Induction.SleepWorker` (cron `37 3 * * *`, queue
  `:induction`): per law and for the gate corpus one checkpointed walk
  seeded from the pass date; a winner better than the walk's root clears
  the held-out precision bar (0.9) before a proposal is filed; rejection
  memory (`Refutations` keys plus rejected proposal digests) and
  open-proposal dedupe keep the pass idempotent for a date, and a
  checkpoint that already completed skips the walk entirely. Pass bar met:
  a planted detector filed with its held-out measure, the same date
  re-running clean, and a rejected detector never re-filed.*
- **S4 — durable checkpointed research runs (the §5 harness).** Oban research job, checkpoint rows,
  derived-seed resume, durable signal delivery. *Pass bar (L0):* a killed job resumes and reproduces the
  checkpointed frontier exactly, on two seeds; a resumed run that disagrees kills the harness. *Built 2026-12-11: the kernel gained
  checkpoint/resume (ash_induction#1: `:on_generation` snapshots, `:resume_state`, `:state` in results,
  bit-for-bit deterministic — proven on two seeds with a JSON-shaped round trip); the host harness is
  `AshEnterprise.SystemOne.InductionCheckpoint` (one row per space + run ref, machinery-updated) +
  `AshEnterprise.Induction.Research` (open/save/resume/complete + the Gate 0 cases digest in the run
  ref) + `AshEnterprise.Induction.ResearchWorker` (Oban, queue `:induction`) + the two durable signals
  (`run_checkpointed`, `run_completed`) emitted by the checkpoint's `:save`. Pass bar met: a killed
  walk resumes through its checkpoint and reproduces the uninterrupted frontier exactly, on two seeds,
  through the checkpoint resource, the facade and the Oban queue.* *Kill:* any
  nondeterminism across resume or concurrency; any run started from a serving path.
- **S5 — resolution spaces (Application C).** **Started 2026-12-14** with match rules (`AshMdm.Induction.Space`, caller:
  `AshEnterprise.Mdm.MatchRuleProposal`). **2026-12-16:** the separator search reads the stored comparisons as
  three-valued facts and proposes rules over two fields (`AshMdm.Induction.Separate`), and the walk is kept as the
  `"match_rules"` review space, so the review reads say which waiting pair a steward should decide next
  (`AshEnterprise.Mdm.MatchRulesReview`, AST-209). Survivorship and merge policies still wait. Only on a named caller. *Pass bar:* set when the caller names
  itself. *Kill/brake:* ADR 0070.
- **Deferred or rejected outright:** the recognition policy (Mechanism 2); new packages (§9 rows 17–18); the
  chain synthesizer (Phase 1's closure stands — composition beyond one operator is an `ash_mdm` package
  change).

**The next sibling programme.** The engine side of the next question — what does the record say is *likely to
happen*, as opposed to what explains what happened — is the [forecasting programme](ash-forecasting.md)
([ADR 0098](../adr/0098-a-forecast-is-an-issued-projection.md)): an issued projection as a pinned record, a
baseline-first runner over recorded workflow history, and the induction seam (`ForecastRuleSpace` over
three-valued guards). It consumes this plan's kernel, split discipline and refutation loop; it adds no new
search machinery and no serving path.

**First six tickets, re-cut to our starting line:**

1. **The contract struct** — the §2 fields as a plain validated struct + builder in the host (no DB): refuses
   untagged corpora, wall-clock budgets, auto-adopt flags; names the `Space`, the splits, the assurance level.
2. **Counterexample records** — S1's per-candidate refutation on the ADR 0079 axes, with suppression.
3. **The checkpoint row + research-job harness** — S4's Oban job, checkpoint shape, derived-seed resume, the
   two durable signals.
4. **The decision-table Space** — S2's `Space`/proposers/`Scorer` over declared DMN inputs, behind the
   verification refusal, with the planted-table fixture. *Built (2026-12-10, #336); the artifact gate
   completed it (2026-12-10): `AshEnterprise.Induction.Artifact.propose_from_search/2` files a winner's
   encoded XML and lineage as `AshEnterprise.SystemOne.DmnTableProposal` (ADR 0079 lifecycle, person-gated
   activation into a draft `Definition`, from where the existing certification/publication gates take over).*
5. **The law-detector Space** — S3's pattern space over recorded hit/miss histories with the held-out
   precision bar.
6. **The rejection-memory mining proposer** — Mechanism 1's first instance, over the mapping-operator corpora
   only, gated by the corpora check. *Built 2026-12-12: `Induction.Mining.load/2` builds the corpus from the
   tenant's validated or active mappings (drafts and retired versions are never mined) and refuses
   `:corpus_empty`; `MappingOps.MiningOps` proposes the mined operators and `MappingOps.propose_field_op/2`
   with `mining:` evaluates them first, stopping on an exact fit and falling back to the exhaustive grid on a
   miss, so a prior costs at most its own size; the corpus digest rides onto the filed proposal's
   `raw["mining"]`. Pass bar met on fixtures: empty corpus refused, mined fit answered in one evaluation, miss
   still answered by the grid with `hit: false` recorded.*

## §9 Decision table

Every material proposal in the brief:

| # | Brief proposal | Decision | Grounding |
|---|---|---|---|
| 1 | A pure symbolic synthesis engine, zero deps, deterministic, budgeted | **ALREADY BUILT** | `ash_induction` (lukegalea/ash_induction; §3); ADR 0096 Decision 1 |
| 2 | Closed IRs only; the IR's checker is the sandbox; candidates are data | **ALREADY BUILT** | ADR 0096 Decision 2; `MappingOps` evaluates via `AshMdm.Mapping.Evaluator.run/3`; `RulesSeparator` compiles via `AshRules.Evaluator.Set.compile/2` |
| 3 | Execution-guided evolutionary search with budgets and crash isolation | **ALREADY BUILT** | `AshInduction.Search` (§1.1) |
| 4 | Boltzmann ranking with an explicit none-of-the-above share | **ALREADY BUILT** | `AshInduction.Posterior`; `Bongard`'s chance-level dummy |
| 5 | `Language` + `Verifier` as behaviours | **REJECT** (as new code) — **ALREADY BUILT** as one behaviour | the closed IR + its own checker behind `Space.valid?/2`/`evaluate/3` (§3); a second runtime is how semantics drift |
| 6 | `Abstractor` (library learning) | **ADAPT** | a `Proposer` over recorded corpora + ADR 0079 rejection memory; gated on an existing solution corpus (§7); never trains on the live tree |
| 7 | `Acquisition` (counterexample-driven, ask for what is missing) | **ADAPT** | host-side, advisory; ADR 0076 is the only route to a question; never unasked predicates (§6 A) |
| 8 | Feasibility gates, not penalties | **ADOPT** (doctrine wording) | already the code's behavior — `valid?/2` refusal, compile-drop counting, verification-time overlap refusal (§4) |
| 9 | Objective J(P) over candidates | **ADAPT** | `Scorer` + `complexity/2` + the structural island; the `Posterior` orders for a person; `calibrated?` stays `false` until ADR 0041 earns it |
| 10 | Four records: candidate / evaluation / assurance / activation | **ADAPT** | mapped onto `CandidateResult`, run stats + `Split.measure/2` + `CalibrationRun`, split manifest + certification, ADR 0079 disposition — no new record kinds (§2) |
| 11 | Durable OTP search with checkpoints and budget bounds | **ADAPT** | host Oban research job + checkpoint row + derived-seed resume; kernel stays process-free; no GenServer-owned frontier (§5) |
| 12 | A signal vocabulary for search events | **ADAPT** | `Ash.Signals` with durable job delivery (`governance/ontology.ex` already uses signals); nothing slow or inferential inline (§5) |
| 13 | Application A: ambiguity, counterexamples, protected held-out, filing | **ALREADY BUILT** in three of four parts; **ADAPT** for counterexamples + ADR 0076 routing | §6 A: `Tuning.Split`, `Splits`, `file_proposal/3` exist; counterexamples are ticket 2 |
| 14 | Application B: the coding harness | **ADOPT** (as a consumer, not a programme) | the handoff exists — `docs/plans/ash-induction.md` §7, git dep, harness owns its IRs, ADR 0058 releases (§6 B) |
| 15 | Application C: resolution | **ADAPT** (defer) | `ash_mdm` resolution/survivorship exist; a Space only on a named caller, sequenced after S2 (§6 C) |
| 16 | Corpora separation between training and evaluation | **ALREADY BUILT** as doctrine | Gate 0's four disjoint splits with traveling manifests (§1.2); the mining corpus is a named optimise-side subset (§7) |
| 17 | Recognition policy / neural amortization ("Lane 3") | **REJECT** now | ADR 0096 Alternatives refuse Nx/Bumblebee in the kernel; possible later as a `Proposer` outside the kernel, behind a nonexistent corpus (§7) |
| 18 | New packages (`ash_synthesis` and kin) | **REJECT** | ADR 0070: modules first where the IR lives; extraction only after two different applications share the abstraction — the brief agrees, hold it to it (§1.8, §8) |
| 19 | A durable self-improvement loop; anything auto-adopting a synthesized artifact | **REJECT** | ADR 0047: nothing learned is applied in serving; activation is `human_only`; the activating person is the author of record (§10) |
| 20 | Wall-clock or cost budgets on runs | **REJECT** | the kernel forbids wall clocks (`ash_induction`'s usage-rules.md); budgets are counts (§2, §5) |
| 21 | Premise: "System One is accepted, not built" | **REJECT** as stale | `docs/adr/README.md` corrections of 2026-10-23 and 2026-12-08; the observe → band → admit path and the statistical learner are built (§1.7) |

## §10 Red lines and stopping rules

**Red lines, carried forward in meaning from ADR 0096 §Decision 7 — this programme inherits them whole and
adds none:**

1. No induction on `ActorContext`, row-access grants, or the compliance guard and projector paths.
2. No live verdict from a proposed rule; the scenario twin only (ADR 0080).
3. No replacement of the random audit sample (`m = 200`) with a disagreement-ranked one.
4. No unasked predicates in an ADR 0076 interview.
5. No `Code.eval`, no persisted AST, no wall-clock timeouts in the kernel.
6. Probabilities are advisory until calibrated on a disjoint split (ADR 0041); `calibrated?` is `false` until
   then — and until then they gate nothing.

Two restatements this plan makes load-bearing: nothing slow or inferential runs inline inside a signal
listener or an emitting transaction (§5); and a person's `approve`/`apply` on any synthesized artifact is
`human_only` — the search never holds the privilege to activate (ADR 0047 point 3, ADR 0079 decision 4).

**Stopping rules:**

| Trigger | Action |
|---|---|
| A planted target unrecovered on its phase's synthetic fixture | the phase stops; the kernel or the adapter is wrong — same bar that gated Phase 0 |
| Any parity drift between kernel counts and the IR evaluator's own partition | stop; the mirroring contract (`ash_induction`'s usage-rules.md) is broken |
| Any synthesized artifact applied or activated without a person's recorded act | immediate programme stop; reversal per ADR 0047; the artifact retires to `rejected` |
| A posterior probability gates, filters or authorizes an outcome while `calibrated?` is `false` | stop the consumer, not the kernel; the use is a violation, not a tuning bug |
| A split overlap or hash collision discovered after a run | the run's lift claims are void; the proposal is suppressed; the work re-runs on disjoint splits |
| A resumed run disagrees with its checkpointed frontier | kill the durable harness; determinism of record is the property everything else cites |
| Any induction touching `ActorContext`, grants, guards or projectors | stop (red line 1); the code is deleted, not quarantined |

## §11 Reversal

This plan supersedes the induction programme's Phases 2–4; S0's built work (kernel, Gate 0, Phases 0–1) is
not touched by the supersession and keeps its own records. On adoption, `docs/plans/ash-induction.md` gets a
dated addendum pointing here (the correction convention: never rewrite the body), and this file takes the
`docs/plans/README.md` row and the generated roadmap q-row.

The reversal is cheap because nothing here adds a state machine or a serving path. Delete the host additions
— the contract struct, counterexample records, the checkpoint harness, the S2–S3 Spaces and their adapters —
and the tree loses the programme without residue: every adopted artifact remains an ordinary human-authored
declaration (rule bundle, mapping, band table) whose lineage cites a learner, the shape ADR 0047 already
records. The kernel's own reversal is ADR 0096's: remove `ash_induction/`, its CI job and its package row.
The split discipline is independent of all of it and survives — its upstream extraction proceeds on its own
row in `docs/UPSTREAM-EXCEPTIONS.md` regardless. What reversal loses is only the unearned: candidate
rankings nobody acted on, checkpoints nobody resumed, and proposals nobody approved.
