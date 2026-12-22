# Rules for working with AshAcceptance

- A spec module uses `AshAcceptance.Spec` with the SAME `surfaces:`, `personas:`,
  `world:` and `gettext:` modules the host's journeys (`AshJourneys.Journeys`) use.
  Never give a spec its own copies: the point is that a rename fails both sides.
  Give it the journeys' `gettext_locales:` too (`[fr: "fr_CA"]`): a run's locale is
  read from the catalog that option names, and a spec without it reads a `fr` run's
  `t(msgid)` and `untranslated` as `unknown`.
- A criterion never names a journey, and a journey never names a criterion. Do not
  put journey ids or step names in criteria. Host test paths belong in `check.test`,
  never in `source` or `wording`; journey matches are computed by `mix ash_acceptance.plan`.
- Ids are `"<item>/AC-<n>"` and immutable. Changing a criterion's wording or what
  it observes needs `version` bumped and `mix ash_acceptance.lock` run. Never edit
  `priv/acceptance/acceptance.lock.json` by hand. To drop a criterion, add
  `retired "reason"` and lock it; never delete a locked one, and never reuse a
  retired id.
- Every observed criterion has `as` and exactly one `act`. Use the interaction
  kinds journeys know (`AshAcceptance.Vocabulary.interaction_kinds/0`), with
  `{surface, id}` targets (`open: surface` for opening one).
- Name fixtures as the world's `fixtures/0` declares them (`{kind, key}`), and
  roles as the personas module's `roles/0` declares them. If the host does not
  implement those optional callbacks, implement them: a criterion naming an
  undeclared role or fixture is refused, by design.
- Prefer deterministic observations (`rows`, `cell`, `text`, `untranslated`,
  `lands_on`, `record`). Use `judged` only for what is genuinely visual or
  semantic, always with a `question`. A judged answer is never a pass on its own.
- Use `check suite: :unit | :integration | :static | :script | :manual | :ci` for
  evidence from a host verification job rather than a journey. Set `test:` to an
  exact `file::test name` when applicable. Missing or skipped results are
  `insufficient`, failed results are `not_met`, and a check criterion plans as
  `check`, not as journey coverage.
- Put manual reproduction steps in `procedure: ["…", "…"]`. They are part of the
  criterion hash and are printed in the packet; do not rely on a test reference as
  a human procedure.
- Declare `deterministic true` on a criterion whose every claim is one of its
  deterministic observations: it is then decided by its facts alone, with no
  judged contradiction search, and compiles without a judge. Do not declare it
  to get past an unavailable judge on a criterion whose wording claims more
  than its observations check: the judged contradiction search is what catches
  that. Adding or removing it changes the criterion's hash, so bump `version`.
- A spec about more than one app gives `apps:` and `default_app:` with the same
  names and default as the journeys. Name a criterion's app with `app :name` only
  when it is not the default, and an observe block's with `observe app: :name,
  after: [...]` only when it is not its criterion's; a block in another app needs
  `after:` interactions in that app.
- A claim about what a server did is `served` (backed only by the backend's span
  in the request's own trace) or `record` (the stored state), never `request`:
  the browser's capture of a request proves the client sent it, nothing more.
  Do not read a capture-only `served` that is `unknown` as a pass.
- `request ..., within: ms` bounds the browser-captured `duration_ms`; `served
  ..., within: ms` bounds the backend span's `server.duration_ms`. A missing
  duration is `unknown`, never a pass. Client acknowledgement under injected RTT
  is checked by the A2UI conformance suite, not by an E2E wall-clock threshold.
- Prove cross-app visibility with `visible {kind, fixture}, within: ms` over the
  journey's `await`; never with a sleep or a retried screen check. A timed-out
  or unrecorded await is `unknown`.
- A criterion that cannot run in CI is `attested by:` a role, with no `observe`.
  It plans as `attested`, never as covered.
- A prose criterion a person checked is attested, not waived: pass the
  attestation in `attestations:` with the criterion's `version` and
  `AshAcceptance.Compile.wording_hash/1` of its wording, computed when the
  person attests. Never recompute the hash from the current wording to keep an
  old attestation alive after the wording changed.
- Run `mix ash_acceptance.plan --check`, `mix ash_acceptance.lock --check` and
  `mix ash_acceptance.export --sdlc --check` in CI. `unreachable` and `partial`
  fail the plan check: unknown is not pass. Fix them by adding or changing a
  journey, never by weakening the criterion without a version bump.
- Configure `ASH_ACCEPTANCE_CHECKS_OUT` and `ASH_ACCEPTANCE_SUITE` in test jobs,
  then register `AshAcceptance.ExUnitFormatter` beside `ExUnit.CLIFormatter`.
  Compile with `checks: AshAcceptance.Checks.load!(path)`; the formatter records
  only test file/name, `ac` tag, suite and status, never assertion output.
- Compile with `--warnings-as-errors`: references the host does not declare are
  Spark verifier errors, reported as warnings otherwise.
- Compile evidence with `AshAcceptance.Compile.run/4`, never by reading
  manifests yourself. Pass `tree:` (full SHAs), a loaded judge, and an
  `AshAcceptance.Evidence.World` that places fixtures in the evidence. Without
  a world, every fixture is unknown, so the verdict is `insufficient`, never
  `met`.
- Treat `AshAcceptance.Judge.Stop` as final. Do not catch it to retry with
  another model, lexical-only recall or a partial candidate. Fix the
  configuration or the endpoint and compile again.
- Configure the judge per host in `config/runtime.exs`, naming environment
  variables, never values. Send a host's evidence only to the endpoints that
  host may use. Voyage needs `zero_day_retention: true`, and only once the
  organisation has it enabled.
- A judged result is `review` until a person certifies a band table
  (`AshAcceptance.Bands`). Do not lower `drop_at` or invent a band table to
  turn `review` into `met`. The person certifying writes it with
  `mix ash_acceptance.bands`; pass it to `mix ash_acceptance.certify --bands
  PATH`. Never write the file on that person's behalf, and never certify one
  without them: `certified_by` is what the signed candidate says admitted
  its judged results. `--family` is the model id the judge's decider and
  verdicter report; certify refuses a table certified for another family.
- `AshAcceptance.Gate.check/2` reads a candidate only. Waive an `insufficient`
  criterion only with a written reason. `review`, `not_met` and `unreachable`
  cannot be waived.
- Certify through `AshAcceptance.Review` and `AshAcceptance.Certification`,
  never by editing a candidate's verdicts. Store decisions, waivers and
  signatures as the host's own rows, and call `check_decision/3`,
  `check_waiver/3` and `check_signature/3` before writing each; pass `qa?:` from
  the host's own role model. Never let a decision or waiver be written after the
  first signature, and never re-sign to "fix" an `invalidated` certification:
  compile a new candidate.
- A deploy asks `AshAcceptance.Certification.gate/3` for exactly its tree. Pass
  `nil` when no certification exists: the gate fails closed.
- Build the review artifact from the candidate and the exact run manifests with
  `mix ash_acceptance.packet --candidate PATH --runs DIR --out DIR --pdf`.
  `packet.html` is the primary review surface; the PDF is read-back-verified by
  ash_paper. A candidate run or figure with a missing/mismatched digest refuses
  the packet.
- Anchor signed statements and packet digests with `AshAcceptance.Chain`; verify
  the chain before release, commit its head through protected Git history, and
  attest the packet artifact with GitHub's artifact attestation. The chain is
  tamper-evident, not self-authenticating: an unanchored head can be replaced.
- Read agent runs into `AshAcceptance.AgentRun` through a host module
  implementing `AshAcceptance.AgentRun.Source` (or `AgentRun.Records` over run,
  step and invocation rows). Leave a field the host did not record `nil`: `[]`
  claims there were none. Run code checks (`compile`, `test`, `probe`) outside
  the agent's tools and record their results on the run; never let the agent
  report its own check results.
- Agent-run criteria are data checked by `AgentRun.Criterion.problems/1`. Pass
  the runs that count to `AgentRun.Criterion.verdict/2` (a mission's final
  attempt, not its repairs). `insufficient` is never a pass.
- Read a host's own records that are evidence but not runs into
  `AshAcceptance.EvidenceRecord` through a module implementing
  `AshAcceptance.EvidenceRecord.Source`. Give each its real observed-at time
  and the end of its validity window; leave `valid_until` `nil` when the host
  has none, and `fields` `nil` when it did not record them. Never stretch a
  window to keep a stale record fresh: a stale record is `insufficient`, by
  design. Pass `now:` to `Compile.run/4` when freshness must be decided at a
  given time, and `manifests:` with `EvidenceRecord.digest/1` of each record as
  stored now to `verify_statement/3`.
- No product nouns in this package: it is generic. Product criteria, wording and
  data live in the product's own repository.
