# ash_induction usage

Pure, deterministic symbolic induction: propose candidate declarations inside a
closed target IR from recorded evidence, rank them, and keep an explicit
out-of-model share. A library, not a service: no database, no long-lived
processes, no side effects.

- The kernel proposes; it never decides. Persisted proposals, approval and
  activation belong to the host's proposal machinery; the activating person is
  the author of record.
- One `AshInduction.Space` per target IR: `root/1`, `canonical_key/1`,
  `valid?/2`, `evaluate/3` and `complexity/2`. `complexity/2` must return a
  non-negative number — the search prunes with it as a lower bound on every
  island score, so a wrong complexity silently destroys recall.
- `c:AshInduction.Scorer.score_case/3` must return a non-negative cost where
  zero is exact; a negative return aborts the whole run with
  `{:error, {:negative_score, _}}` rather than ranking garbage.
- Proposers receive and return a `:rand` state. Never seed the process-local
  RNG inside a proposer; thread the given state or the run is
  machine-dependent. A proposer that raises is recorded in
  `crashed_proposers` and the search continues.
- Results are deterministic in `seed` and options, and identical across
  `concurrency` values. Do not add wall-clock timeouts, `DateTime.utc_now/0`
  or process-dictionary reads inside a `Space`, `Proposer` or `Scorer`.
- `AshInduction.Posterior` is a display-ordering device: `calibrated?` is
  always `false`. Never gate, filter or authorize on its probabilities until
  the host has calibrated them on a disjoint held-out split.
- `AshInduction.Bongard` mirrors three-valued evaluation exactly: strict
  `===` equality, absence resolved by the schema's `missing` declaration,
  clause-order short-circuiting for conjunctions. Its `unknown` counts are
  part of the score, never folded into `in` or `out`.

Call `AshInduction.search/5`, `AshInduction.posterior/2` or
`AshInduction.separate/5` at the top level; the behaviours are the extension
points, the modules are not called directly.
- `AshInduction.Contest` is the only place a forecast-style claim is decided:
  state the comparators, the minimum relative Brier gain and the minimum
  held-out cases *before* looking (`verdict/3` has no defaults on purpose). A
  contender that abstains is reported as abstaining, never scored.
- A claim from `AshInduction.Contest.verdict/3` rests on a point estimate. On a
  few hundred cases that is inside noise, so a pre-registered claim should also
  require `AshInduction.Contest.paired_interval/3` to put its whole interval on
  the challenger's side of zero. Seed it and fix `resamples` in the
  registration.
