# The induction programme

**Status: partly built (2026-12-08)** — see [ADR 0096](../adr/0096-symbolic-induction-produces-proposals.md).
Built: the pure `ash_induction` kernel, Gate 0 (the four-way split discipline, in the host with an upstream
extraction row), and Phase 0 (the `ash_rules` separator adapter with planted-rule recovery and exact evaluator
parity). Planned: Phases 1–4. Deferred: Phase 5.

This document specifies how the repository takes on symbolic induction — bounded search over a closed target IR
that proposes candidate declarations from recorded evidence — without breaking the doctrine the platform already
argued: models observe, declarations decide ([thesis 8](../manifesto/08-models-observe-declarations-decide.md)),
learning produces proposals and only a person activates ([ADR 0047](../adr/0047-learning-produces-proposals.md)),
a proposal is fenced, checked and remembered ([ADR 0079](../adr/0079-a-proposal-is-fenced-checked-and-remembered.md)),
thresholds are earned on held-out data ([ADR 0041](../adr/0041-thresholds-are-dmn-earned-by-calibration.md)).

## §1 The verified audit

The research report this programme came from (a Perplexity deep-research on the AlexNot paper) was audited against
the primary source and this tree on 2026-12-08. Six corrections, each verified in code:

| # | The report said | The tree says |
|---|---|---|
| 1 | ADR 0047 is "accepted, not built" | Partly built: `AshMdm.Tuning` (Fellegi–Sunter weight learning), a replay over steward verdicts (`AshMdm.Learning` since 2026-12-14), `AshJudgments.Calibration` (band-table proposals), four proposal resources. The index carries the dated correction. |
| 2 | A 4-way split discipline exists to adopt | It existed only in prose. Built under this programme: `AshEnterprise.SystemOne.Splits`, enforced at `CalibrationInput` and `BandTablePublication` — with an upstream extraction row in `docs/UPSTREAM-EXCEPTIONS.md`. The MDM proposal path's held-out split landed natively in `ash_mdm` (S1-108/S1-114) while this programme ran; this plan adopts it rather than its own interim. |
| 3 | Induction needs a new proposal state machine | ADR 0079 owns proposals; there are already four state machines. The kernel stays value-only; the host files proposals through its existing machinery. |
| 4 | The rules IR is numeric ranges | `AshRules.Ir` is `:has`/`:neg` triple conjunctions, strict `===`, three-valued absence (`missing: false | :unknown | :no_fact`), clause-order short-circuiting (`AshRules.Evaluator.Set`). |
| 5 | `ash_decisions` needs a reviewer-override resource | Verdicts already live in `ash_judgments` (`HumanVerdict`), `ash_mdm` (`StewardVerdict` via `MatchCandidate`) and `ash_compliance` (`PolicyOverride`). Nothing new is wanted. |
| 6 | A calibrated Bayesian posterior is the win | `bayes_posterior.py` is a 60-line display-only Boltzmann softmax; its ablations show proposers carry most of the lift and ~half of the demonstration-exact programs fail held-out data. The kernel ships `calibrated?: false` and earns calibration only through ADR 0041's path. |

Ported: the engine, not the ARC DSL. Of the repository's ~1 MB, the reusable core is `search_transform.py`,
`score_transform.py`, `bayes_posterior.py` and the solver loop (~65 KB). Programs become terms in the target IR,
run by the IR's own evaluator; the sandbox is the IR's checker, not stripped builtins.

## §2 Gate 0 — the split discipline (built, host interim)

The discipline: `optimise` (what a learner may touch), `calibration` (what a claim is earned on), `test`
(held back), `audit` (drawn only by audit sampling) are disjoint by construction, and the disjointness travels
with the artifacts.

Built in the host, zero migrations:

- `AshEnterprise.SystemOne.Splits` — deterministic salted SHA-256 draws (`assign_split/2`, never `:audit`),
  set digests (`split_digest/1`), overlap refusal (`verify_disjoint/2`), eval-set document partition
  (`partition_eval_pairs/2`: legacy passthrough, mixed-annotation refusal, optimise/calibration collision
  refusal, empty-calibration refusal, a manifest with counts and hashes), and publication-time verification
  (`verify_calibration_run/2`).
- `SystemOne.CalibrationInput` partitions before mapping pairs; the manifest rides in `run_attrs` under
  `metrics["splits"]` — never in `pass_bar`, which the package verifier compares numerically — and is hashed
  into the run's record hash by the package's own derive change.
- `SystemOne.BandTablePublication` folds `verify_calibration_run/2` findings into its existing
  `{:error, {:not_verified, findings}}` refusal.
- The MDM proposal path's held-out split is carried natively by `ash_mdm` since S1-108/S1-114
  (`AshMdm.Tuning.Split` under `MatchLearning.split_options/0` — seed, 30 % held-out, a ten-verdict minimum):
  `propose` tunes on the tune set, replays the held-out set, records the split's parameters and the lift on the
  proposal, and its `evidence_text` says it to the reviewer. Explicit per-id holdouts remain an
  `ash_mdm` option to propose upstream if a caller ever needs one.

**Upstream extraction (ADR 0070).** The general shape belongs in `ash_judgments`:

- `Calibration.Fragment` and `Calibration.SampleFragment` gain an optional `split_manifest` map (schema v2:
  `{"disjoint": bool, "calibration_split_hash": ..., "optimise_split_hash": ..., "test_split_hash": ...,
  "audit_split_hash": ..., "counts": {...}}`) and `Calibration.verify/3` gains the disjointness and
  collision findings this host's `Splits.verify_calibration_run/2` implements.
- The eval-set JSON schema gains optional `"split"` per pair, optional document-level `"optimise_ids"`, and the
  same refusals (`mixed_split_annotations`, `invalid_split`, `split_overlap`,
  `optimise_calibration_hash_collision`, `empty_calibration_split`).
- Host exit (done 2026-12-10): upstream landed as lukegalea/ash_judgments#65 (`Calibration.Splits`, the
  fragment columns, the `verify/3` findings; #66 cleared the audit that had gone red on their main), this
  repo bumped the pin, `CalibrationInput` and `BandTablePublication` now call the package, the host
  `Splits` module and its test are deleted, and the `docs/UPSTREAM-EXCEPTIONS.md` row is removed.

## §3 The kernel (built)

`ash_induction` — a sparse package, zero dependencies, zero DB:

- `AshInduction.Space` — one per target IR: `root/1`, `canonical_key/1`, `valid?/2`, `evaluate/3`, `complexity/2`
  (a lower bound on every island score, so pruning is sound).
- `AshInduction.Proposer` — bounded, pure, rng-threaded; a crash is recorded and the search continues.
- `AshInduction.Scorer` — non-negative per-case costs; an optional structural distance feeds a second island.
- `AshInduction.Search` — execution-guided evolution: per-generation proposer seeds derived from
  `(seed, generation, proposer)`, deduplication by canonical key, complexity branch-and-bound across three
  islands (total, structural, per-case), all-time elites for parents, early stop and an evaluation budget.
  Deterministic in seed and options, identical across `concurrency`.
- `AshInduction.Posterior` — log-sum-exp Boltzmann over the ranked top-k plus a synthetic out-of-model entry;
  `predict_distribution/3` pools predictions and routes broken candidates to out-of-model;
  `disagreement_entropy/1` orders a Phase 4 queue. `calibrated?` is always `false`.
- `AshInduction.Bongard` — three-valued separator search over `:has`/`:neg` probes with the target evaluator's
  exact semantics: strict `===`, absence by the schema's `missing`, clause-order conjunction (both orders scored
  when unknowns can differ), a chance-level dummy so unseparable cohorts hand their mass to out-of-model.

## §4 Phase 0 — the `ash_rules` separator (built)

`AshEnterprise.Induction.RulesSeparator.explain_cohort/5` takes a `KycRules`-style bundle, admitted facts, and
two cohorts; validates the facts through `AshRules.Facts.prepare/2`; searches; compiles every surviving
separator into `AshRules.Ir.Predicate`s over a designated `subject` variable; validates them with
`AshRules.Evaluator.Set.compile/2` (uncompilable candidates are dropped and counted); and returns IR predicates,
compiled set plans, kernel counts and the posterior. `verify_parity/5` runs the evaluator's own membership and
counts both cohorts.

Proof: `test/ash_enterprise/induction/rules_separator_test.exs` — planted one-predicate (`:has`, `:neg` under
`:no_fact`), two-predicate conjunction and unknown-absence cohorts recovered; every separator's counts equal
`AshRules.Evaluator.Set`'s partition; `unknown` never folds into `in`/`out`; uncorrelated cohorts hand their
mass to out-of-model; uncompilable candidates are counted. Roadmap: `q60`, item `ai-governance`.

Pre-registered pass bar (met): recovery of all four planted separators with exact parity on synthetic cohorts
over the real KYC fact schema. Kill criteria: a planted separator unrecovered, or any parity drift — the kernel
or the adapter is wrong, and the phase stops.

## §5 Phases 1–4 (planned, MDM-first)

Each phase follows the same shape: one closed IR, one `Space`, a proposer catalog derived from the IR's own
declared operations (Ash/Spark introspection, never string munging), the Gate 0 split on every learner, a
pre-registered pass bar on synthetic fixtures before any real cohort, proposals filed through ADR 0079, and
what-if checks on the ADR 0080 scenario twin.

- **Phase 1 — `ash_mdm` (built 2026-12-09).** Built:
  `AshEnterprise.Induction.MappingOps.propose_field_op/2` — the argument-closed operator grid (`identity`,
  `trim`, `collapse_whitespace`, `fold_accents`, `case` down/up, `parse_decimal`, `parse_date` none/mdy/dmy)
  searched per target field over recorded `{source, target}` pairs, every candidate evaluated through
  `AshMdm.Mapping.Evaluator.run/3` itself (what ranks is what would run), an operator that refuses one source
  value missing that pair rather than crashing, and the posterior's out-of-model share earned definitionally:
  only an exact fit takes probability mass, so a field with no exact fit reads `unknown_share == 1.0`. And
  `AshEnterprise.Induction.MatchRuleSearch.search/5` — the structural variant family over a rule set (the base,
  each single-rule drop, the `AshMdm.Tuning` output with each drop and the floored rules dropped) measured on
  the held-out verdict split through `AshMdm.Tuning.Split.measure/2`, ranked by precision lift, then recall
  lift, then simplicity; variants with insufficient evidence rank last. Both proven on synthetic fixtures with
  planted answers (`mapping_ops_test.exs`, `match_rule_search_test.exs`). The filing is built too:
  `MappingOps.file_proposal/3` records the search on the mapping's proposal provenance
  (`Mdm.MappingProposal`, stage `:deterministic_only` — the same row an LLM proposal lands on), greenmask
  replaces it in production copies like every proposer's raw output, and the draft is activated, edited or
  rejected by a person. Phase 1 is complete. **Since 2026-12-14** the match-rule search lives in `ash_mdm`
  (`AshMdm.Induction`, over this kernel's `Space`), replaces `MatchRuleSearch`, and runs nightly
  (`AshEnterprise.Mdm.LearnMatchRulesWorker`).
- **Phase 2 — `ash_decisions`.** Target: multi-column decision-table rows inside an immutable versioned DMN
  bundle. Space: rows as term tuples over the table's declared inputs, checked by
  `AshDecisions.Verification.DecisionTable` (region algebra: completeness and overlap are compile-time facts, so
  an overlapping proposal is refused, not ranked). Split: judgment-ledger verdicts per question family.
  Pass bar: recovers a planted table on synthetic inputs with zero overlap findings and calibration earned on
  the held-out split through the existing `Calibration` path.
- **Phase 3 — `ash_agent_tools`.** Target: project laws (`extra_laws` predicates over Elixir/HEEx source text)
  and `Gate` questions. Space: the law registry's detector kinds (`:line`, `:mount`, `:window`, `:file`) with
  pattern candidates over recorded hit/miss histories. Pass bar: a planted law recovered from a corpus of
  flagged files with precision ≥ 0.9 on held-out files; proposals enter the same gated release flow as ADR 0058
  evaluations. Wake/sleep: the "sleep" pass mines the rejection memory (ADR 0079) and the recorded hit ledger to
  seed new proposer candidates; nothing trains on the live tree.
- **Phase 4 — the disagreement queue.** When top candidates disagree about a subject (posterior entropy above a
  calibrated threshold), the subject is queued for a person — a review queue, never a substitute for the random
  audit sample (`m = 200` stands). Queue membership is advisory metadata on a proposal; it never gates a
  compliance outcome and never reorders an ADR 0076 interview.

**Phase 5 — deferred (out of core).** The ODE-dynamics variant needs numeric curve fitting outside pure Elixir's
comfort zone; it stays a research tier behind its own adapter if it ever earns a caller. No option, field or
callback is added to the kernel for it (ADR 0070's brake).

## §6 Red lines (restated from ADR 0096)

1. No induction on `ActorContext`, row grants, or compliance guards/projectors.
2. No live verdict from a proposed rule; the scenario twin only (ADR 0080).
3. No replacement of random audit sampling.
4. No unasked predicates in interviews (ADR 0076).
5. No `Code.eval`, no persisted AST, no wall-clock timeouts in the kernel.
6. Probabilities are advisory until calibrated on a disjoint split (ADR 0041); `calibrated?` is `false` until then.

## §7 For other consumers (and for the coding harness)

Everything above is the durable handoff: this file for the programme, [ADR 0096](../adr/0096-symbolic-induction-produces-proposals.md)
for the decision, `ash_induction/README.md` and `ash_induction/usage-rules.md` for the kernel's contract, and
roadmap `q60` for the ledger claim with its proof test. A consumer outside this repository — the coding harness,
say — takes the kernel as a sparse dependency (no deps of its own):

```elixir
{:ash_induction,
 git: "https://github.com/lukegalea/ash_enterprise.git",
 sparse: "ash_induction"}
```

and then does exactly what §5 prescribes, with its own corpora as the recorded evidence:

- **One `Space` per target IR.** The harness's closed IRs are its own: law detectors (`AshAgentTools.Laws.Source`
  kinds over source text), judge prompt variants, CI-failure clusters. The IR's own checker stays the sandbox;
  the kernel never runs code.
- **Proposers mine recorded outcomes.** The harness already records what works: eval runs, judge verdicts, CI
  failures, iron-law hits. `Proposer`s are bounded functions over those corpora; a crash is recorded and skipped.
- **Gate 0 before tuning anything.** Whatever the harness calibrates (judge thresholds, law precision claims)
  gets an `optimise` split disjoint from its `calibration` split, carried as a manifest. `ash_mdm`'s
  `AshMdm.Tuning.Split` and this host's `AshEnterprise.SystemOne.Splits` are the two worked examples of the shape.
- **The posterior stays advisory.** `calibrated?: false` until the consumer earns calibration on a disjoint
  held-out split; `disagreement_entropy/1` orders a human-review queue without replacing random audit sampling.
- **Deterministic lineage.** Same seed and options, same result: every proposal can cite the exact search that
  produced it, and the citation replays.

Red lines travel with the kernel (ADR 0096 §Decision 7): nothing induces on authorization or live compliance
paths, nothing auto-adopts, and the activating person is the author of record.

## Addendum — 2026-12-09: superseded from Phase 2 on

PR #326 landed this plan's Phase 0 (the `ash_rules` separator), Gate 0 (the four-way split discipline) and Phase 1 (the `ash_mdm` mapping search and its disjoint held-out lift). The external review that started the programme then grew into **[the Ash Synthesis programme](ash-synthesis.md)**, which subsumes the remaining phases: what this plan called Phases 2–4 are re-staged there as the decision-table Space (S2), the harness's verified-transformation learning, and the disagreement queue, with the problem contract, the four separated records, the assurance ladder and the stopping rules made explicit. Phase 5 (dynamics discovery) stays deferred as before. Read that plan for what is next; this one stands as the audit and the record of what landed.
