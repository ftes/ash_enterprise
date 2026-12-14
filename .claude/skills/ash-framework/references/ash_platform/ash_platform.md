# Rules for working with AshPlatform

- Every resource of a host uses the host's base (`use MyApp.Resource`), which uses
  `AshPlatform.Resource`. Opting out of a battery is explicit and local (`audit?: false`,
  `archival?: false`), never silent.
- Never use `forbid_if` for row access. Authorization is a union of grants; a `forbid_if`
  breaks additivity. `forbid_if` is only for concerns that are not row access.
- A policy check never queries. Everything it needs is in the actor context
  (`AshPlatform.Security.ActorContext`), built once per request and attached to the actor.
  A check that queries is a bug.
- Building a context raises `AshPlatform.Security.ActorContext.Unavailable` when a read
  fails. Do not rescue it into an empty context: no grants and unknown grants are different
  answers. In `extend/3`, read with `AshPlatform.Security.ActorContext.read_all/2`, and
  rescue it only for a field that decides no access, such as a feature flag.
- Narrow an action with the base's options, not with a hand-written policy:
  `human_only:`, `machinery_only:`, `engine_only:`, `self_service:`,
  `changes_authority:`. The verifiers refuse a misspelt or contradictory declaration at
  compile time.
- A field that only some readers may see goes in `secured_fields:` and must be
  `sensitive? true`, so the audit log does not keep its value.
- Name the host's `AshPlatform.Security.TenantReferences` module on the base
  (`tenant_references:`). A validation that looks at a row the caller named asks
  `AshPlatform.Changes.OwnTenantReferences.refers_within_tenant?/3` first, so its message
  does not answer for another tenant's row.
- A system actor comes from the host's catalogue (`MyApp.SystemActor.oban()`), never a
  bare atom or map. An `unprivileged` name is an attribution label with no authority.
- Work done for someone else is attributed with `AshPlatform.Attribution.acting_as/2`;
  provenance then records both the subject and the operator.

## Laws (proofs about this package's code)

- `laws/` holds Lynx laws — Elixir functions whose `requires:`/`ensures:` statements are
  proved by Lean's kernel against the translated code. They are not tests: a test samples
  inputs, a law holds for every input in its stated domain.
- Run them with `MIX_ENV=laws mix test laws --only laws`. That env is the only one that
  compiles Lynx (its compile step builds Lean), so a default `mix test` must never need a
  Lean toolchain. Laws stay outside `test/` for the same reason.
- Read `.claude/skills/lynx-laws/SKILL.md` before writing one: it carries what the
  programme measured about stating laws over `Lynx.Term`, the `simp`/`decide` split, the
  cutoffs the standard library needs, and the examples under `deps/lynx/examples/` worth
  copying from.
- Only statements transfer between codebases. A proof is about this code at this commit;
  what travels is the law — roundtrip, idempotence, equivalence against a reference, or
  totality.
- A law's moduledoc says what is proven and what is only measured. Anything behind a
  query, a socket or a clock is measured.
