# AshPlanning usage rules

- Planning **proposes**; people commit. Never apply a candidate from machinery. Apply,
  approve and reject are host actions behind human-only policies — the package ships none.
- Fragments are pure shape. Add policies, multitenancy, ownership, audit, relationships,
  the data layer and sealing of `problem_payload`/`result_payload`/`assignments`/
  `violation_details` in the **host** resource. Fragments never reference host modules.
- Hosts must set `config :ash, default_string_length_count: ...` (fragments use string
  length constraints). Data layers without native identity checks (ETS) need
  `pre_check_with` — a host concern.
- Honest outcomes: `:infeasible` only when UNSAT is proven; a timeout with an incumbent is
  `:feasible` + `complete?: false`; without one, `:unknown`. `optimality: :proven` only with
  a solver certificate — a checker is never one.
- Numbers are `Decimal`, never `Float`. Violations carry structural values only.
- Validators (`AshPlanning.Validator`) must be written independently of the model; do not
  share lowering code between model and validator. Intervals are half-open `[start, end)`.
- Look a binding up by `AshPlanning.Fragment.Binding.selector(model_key, purpose)`: it is
  the exact string `:bind` stores. Never spell the selector JSON in host code.
- Snapshots carry references and hashes only. Verify with `AshPlanning.Snapshot.verify/1`;
  the cross-host golden digest is asserted in this package's tests.
- Solverl is optional. Guard calls with `Code.ensure_loaded?(AshPlanning.Backend.Solverl)`.
  The Solverl backend refuses to run without `prlimit` (`:resource_governor_unavailable`)
  and never kills by process name.
- Fixtures in `test/` and `priv/` are synthetic. `mix planning.boundary` enforces it.
- A model is `use AshPlanning.Model, otp_app: ...` plus `model :key do ... end` and the
  behaviour's callbacks. Run every model through `AshPlanning.Loop` (`prepare/3`,
  `solve/4`, `check/5`) as the host's machinery actor; do not copy the loop into a host.
- A host whose model files are published data (each model version names its own
  files) implements `definition/1` instead of declaring `model :key`: the definition of
  one published version, or `:error` for a version it does not serve. The loop finds the
  model by the version (`AshPlanning.Model.for_version/2`) and passes `:model_version`
  to `check/5`. `build/4` may return `:definitions` it resolved while building (a
  decision it evaluated); they are pinned after the binding's.
- `build/4`'s `body` is the problem payload: `"data"` is the MiniZinc data, every other
  key is the model's own. `validate/2` receives the whole payload.
- Apply through `AshPlanning.Changes.ApplyCandidate` on the host's `Candidate.apply`. Its
  fence is `AshPlanning.Fence`: `current_inputs/2` must return the inputs as they are now,
  built the same way `build/4` built them, and a host whose writes must not race a
  concurrent edit reads its sources `FOR SHARE` there. `apply_plan/3` returns
  `{:error, {:refused, error}}` for a write-time refusal, so the apply is settled
  (`mark_stale`, then `reject`).
- To show a reviewer what an apply would write, a model implements the optional
  `edits/3` (pure: reads as the viewer, writes nothing; make `apply_plan/3` write what it
  computed where it can) and the host calls `AshPlanning.Loop.preview/2`. It returns an
  `AshPlanning.EditSet`, `{:error, {:drift, entries}}` when the fence would refuse,
  `{:error, :decided}` for a closed candidate and `{:error, :no_preview}` for a model
  without `edits/3`. Never show `:no_preview` as "no changes": an empty set is a preview
  that found nothing to write. Test each preview against its apply with a property test.
- A host that seals `problem_payload`, `result_payload` or `assignments` passes `:unseal`
  to the loop and the change. The package never decrypts anything itself.

- Compare scenarios with `AshPlanning.Compare`: `snapshot/2` per scenario, then `paired/3`.
  Both scenarios must read the same random numbers per run key; the module pairs by key
  and cannot check the draws. Show the interval and the dropped runs with the mean. Keep
  the `SIMULATION` label on whatever you render, and never feed a comparison into an
  operational report. A result with `interval: nil` has too few pairs for one.
