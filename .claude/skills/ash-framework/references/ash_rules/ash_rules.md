# ash_rules usage rules

_Rules for working with the ash_rules library, for humans and agents alike._

## What this package is, and is not

A pure rule-engine Spark DSL. `use AshRules` gives a module a `fact_schema` and
top-level `rule` declarations that compile into an immutable, content-hashed
`AshRules.Ir.Bundle`; `AshRules.evaluate/3` gives verdicts back. Bundles in,
verdicts out. There is no storage, no web layer, no supervision tree, no
notifications and no persistence of results — the package's `application` is
empty on purpose (`mix.exs`: `extra_applications: [:logger, :crypto]` only, the
`:crypto` is the SHA-256 content hash). Projecting results into host state is
`ash_compliance`'s job. If a change adds I/O to evaluation, it is in the wrong
package.

## The architectural line

> **Missing data is never a pass — and never silently a violation.**

Every fact declares what absence means (`:false`, `:unknown`, `:no_fact`), and
`missing: :unknown` facts make probing rules `:unknown`, which never collapses
to `compliant`. Do not work around this by feeding placeholder facts to make a
rule evaluate; fix the schema's absence semantics or fix the pipeline that
should have supplied the fact.

## Rules

1. **Rules are data, not code.** A rule set compiles to a content-hashed
   `AshRules.Ir.Bundle`. Never persist quoted AST, never `Code.eval` rule
   content, never round-trip rules through Elixir terms when the wire format
   is what you mean. Tenant rules arrive as decoded JSON and pass the same
   verifiers as DSL-authored ones (`AshRules.Ir.decode/1` reuses the DSL's
   verifiers — unknown predicates, type mismatches, unbound variables, missing
   outcome/severity/gap; a refusal is a refusal no matter which door the rules
   came through).
2. **Validate before activation, never at evaluation.** Compile-time
   verification is the product: a rule that reaches production with an
   unbound variable has defeated the entire design. When adding rule
   features, add the verifier and its negative test in the same change.
3. **Declare the combining algorithm knowingly; default is `deny_overrides`.**
   `combining/1` accepts the four XACML-derived algorithms —
   `deny_overrides` (default; worst applicable outcome wins),
   `permit_overrides`, `first_applicable`, `only_one_applicable`. Under
   `only_one_applicable`, two applicable rules are `:error` by design: two
   rules claiming sole jurisdiction is a misconfiguration, not a tie to break.
4. **Type every fact, and declare absence on purpose.** `fact_schema` entries
   are `fact :name, :type` with `one_of:` closing an `:atom` or `:string`
   fact's vocabulary. The `missing:` option is the integrator's trap — three
   semantics, one default:
   * `false` (the default) — absence counts as the value `false`, *and the
     absence is reported* in the result's missing facts;
   * `:unknown` — absence makes every rule probing the fact `:unknown`,
     never silently false;
   * `:no_fact` — absence is an expected, meaningful state: probes behave
     like `false`, and nothing is reported.
   "We have no data" and "we know it is false" are different answers; the
   auditor reads the difference in `missing_facts`. Declare `missing:
   :unknown` whenever a probe decides compliance.
5. **Every rule carries an id, a severity, and — if it can fire
   `:noncompliant` — a gap.** `rule "statement", id: ..., severity: ...` with
   `when_requires has(subject, predicate, value)` applicability triples,
   `fails_when neg(...)` failure conditions, and `outcome :noncompliant, gap:
   "..."`. The verifiers refuse an id-less or severity-less rule, and refuse
   a `:noncompliant` outcome without a gap — the unfiled finding is the one
   that cannot be waived, tracked or aggregated. `neg/3` cannot introduce
   variables (absence cannot bind); `%{variable}` message placeholders render
   from the match bindings.
6. **Equality is strict, with no numeric coercion.** `AshRules.Ir.values_equal?/2`
   is `===`: a rule that says `80` does not match a fact that says `80.0`.
   Declare the fact type the producer actually writes.
7. **Open names are strings; the IR never makes an atom.** Fact names,
   `one_of` values, dependencies, variable names and the values of `:atom`
   facts are strings in the compiled IR, the decoded IR and every result
   (bindings are `%{"account" => ...}`, triples are `{subject, "status",
   "active"}`). The DSL, `Fact.new/3`, `Var.new/1`, `Predicate.new/4` and
   `AshRules.Facts.prepare/2` still accept atoms there and convert them, so
   `{:customer, :status, :active}` is a valid fact. `:atom` is still the type
   name: it means "a symbolic name, held as a string". Never turn a name back
   into an atom yourself.
8. **Facts are `{subject, predicate, value}` triples, and the subject is
   opaque.** The predicate must be declared in the bundle's fact schema and
   the value must type-check — both refusals name the fact and the fix.
   Subjects are never converted: a variable that joins an `:atom` fact's
   value (a string) to a subject position only matches string subjects. But the *subject* travels through the wire untouched: encode a bundle
   whose DSL says `has(:customer, ...)` and the JSON carries `"customer"`;
   decode it and the probe's subject is the *string*. Strict equality means a
   fact emitted as `{:customer, :status, :active}` never matches a decoded
   bundle's `"customer"` probes. When a bundle has crossed `encode!/decode`
   — any bundle that went through a control plane did — emit facts in the
   post-compile spelling (string subjects). This exact mismatch is the trap
   the clinic-demo guard's `@subject "appointment"` comment documents.
9. **Read `overall` first.** `AshRules.evaluate/3` (module or bundle, facts,
   opts `:evaluator`/`:seed`) returns `{:ok, %AshRules.Result{}}` whose fields
   are the audit report: `overall`, per-rule `requirements` (outcome, gap,
   message, bindings, consumed/probed/missing facts), `derived_facts`,
   `missing_facts`, `bundle_hash`, both revisions, the combining algorithm and
   the seed. `AshRules.Result.findings/1` lists the fired requirements.
   `:unknown` and `:error` never collapse to `:compliant` — the property
   suite asserts it (`AshRules.Outcome.blocking?/1` names the two).
10. **Hosts block on the three bad outcomes.** A caller gating an action on a
   verdict refuses when `overall in [:noncompliant, :unknown, :error]` and
   proceeds only otherwise. Treat that triple as one unit everywhere; a guard
   that blocks `:noncompliant` but passes `:unknown` has reinvented the bug
   the lattice exists to prevent.
11. **Findings must be filed, parity is a contract, determinism is
    structural.** A `:noncompliant` outcome without a gap reference is
    refused (rule 5). Direct and Wongi must decide identically — extend the
    parity corpus in the same change that adds IR features. Never introduce
    iteration over maps, random ordering or time into evaluation; sort, then
    emit. Evaluation reads, it never writes.
12. **The IR round trip is lossless, and the hash is the identity.**
    `AshRules.Ir.encode!/1` → `decode/1` reproduces the bundle byte-for-byte:
    the content hash survives the trip, and `decode ∘ encode` is idempotent
    from the first decode on, and the decoded bundle equals the compiled one
    term for term, apart from subjects, which travel as JSON (proved by `test/ir_test.exs` "a compiled bundle
    survives a JSON round trip", over a rule set exercising variables, `neg`
    clauses, gaps, absence semantics and `combining`). The hash is stable
    across declaration order and changes whenever a rule or a schema entry
    changes. Rules are stored sorted by id; Spark metadata is stripped before
    hashing. Never "fix" a hash mismatch by re-hashing — the content changed.
13. **Three evaluators: one behaviour with two engines, and the set
    evaluator beside it.** The `AshRules.Evaluator` behaviour has two
    per-subject engines. `AshRules.Evaluator.Direct` is the default and has
    zero runtime dependencies; `AshRules.Evaluator.Wongi` exists only when the
    host ships the optional `wongi_engine` dep, and is a stub returning
    `{:error, :wongi_not_available}` otherwise. Never call a per-subject
    engine module directly; go through `AshRules.evaluate/3`'s `:evaluator`
    option. `AshRules.Evaluator.Set` does not implement the behaviour — it
    answers set membership, not a per-subject result (rule 14).
14. **Sets read the same vocabulary, three-valued.** `AshRules.membership/4`
    (or `AshRules.Evaluator.Set`) compiles IR predicates into Ash queries over
    facts and partitions subjects `in` / `out` / `unknown` — ADR 0048. It
    reads admitted facts only, never observations: scores order, facts decide.
    `unknown` is its own partition and must never be folded into `in` or
    `out`. Set equivalence with the per-subject evaluator is a property of the
    suite — if you change matching semantics, both change together and the
    property (`AshRules.SetMembershipPropertyTest`) is the arbiter.
15. **Standing-query events are partition diffs, never verdicts.**
    `AshRules.Standings.diff/2` yields one event per subject whose
    three-valued verdict changed, and the transition table is the contract:
    `:left` is `in → out` only (`in → unknown` is `:became_unknown`),
    `:entered` is anything-to-`in`, and `unknown → out` is `:resolved_out` —
    never silence, never a `:left` (the subject was never in). Events derive
    from admitted facts only. Build the query with `Standings.query/3` (pass
    `hash: bundle.content_hash` when the events should name an activated
    bundle rather than the predicates' own hash), and use `Standings.run/4`
    for the round trip: it re-derives both partitions through the set
    evaluator, diffs, and returns `{:ok, events}` (`{:ok, []}` for an empty
    diff). To fan events out, emit from your own action (an Ash signal or a
    notifier) in the host. The package does not deliver events: it has no
    registry, no handler behaviour and no delivery state. If you change the
    table, `AshRules.StandingsPropertyTest` and its deterministic table tests
    change in the same commit.

16. **Replay before activating a changed bundle.** `AshRules.Replay.run/3`
    takes the candidate bundle, recordings (`%{id, facts, outcome,
    bundle_hash}`, as the host stored them) and `bundles:` (the bundles the
    recordings were made under), and classifies each case `:now_fails`,
    `:changed`, `:still_passes`, `:unchanged` or `:unreproducible`, with the
    rules whose outcome changed. A case is compared only after its facts
    reproduce the recorded outcome under the recorded bundle. A candidate rule
    reading a predicate the recorded bundle did not declare makes the case
    `:unreproducible`; so does anything missing from the recording. A release
    gate treats `:unreproducible` as not replayed, never as a pass, and a pass
    that becomes `:unknown` is `:now_fails`. To judge one control, read the
    case's `gaps`, not its overall outcome: a subject that fails one control
    and now fails a second is `:noncompliant` before and after. `nil` in a gap
    means no rule is filed there, or (`unrecorded`) a rule that reads a fact
    nobody recorded; neither is a pass. Replay reads only its arguments: load
    the facts and bundles before calling it.

## Showing a rule to a person

Use `AshRules.Describe.bundle/2` or `rule/3`, and never a model's paraphrase:
the sentences are computed from the rule, including what it does when a fact is
missing. They quote each fact's `description`, so write one a reader outside
the code understands. `:translate` takes the host's catalogue.

## Guarding a host action (the reference pattern)

The pattern for gating a state-machine action on a bundle — implemented by
`ClinicDemo.Scheduling.Changes.ComplianceGuard` in the clinic-demo host, and
host-agnostic here:

1. **Build facts** as plain triples about the transition being attempted, in
   a vocabulary about policy (e.g. `{subject, :patient_weight_recorded,
   true}`), not about storage. Post-compile spelling for subjects (rule 8).
2. **Decode the *activated* bundle** — `AshRules.Ir.decode(bundle.rules_json)`
   — never evaluate a rule module directly; what is in force is a row, not
   code.
3. **Evaluate and block on the triple** `[:noncompliant, :unknown, :error]`
   (rule 10), with the fired rules' gap texts as the refusal message.
4. **Step aside when no bundle is active** (a fresh host is not noncompliant),
   **fail closed** when a bundle cannot be decoded or evaluated (the one
   state a compliance guard may never occupy is "the rules were unreadable,
   so proceed"), and **record the evaluation after the transaction,
   best-effort** — the audit row is written after the fact and its failure is
   a warning, never a veto of a decision that legitimately passed.

## Agent integration

`ash_agent_tools` ships rules tooling that activates behind this package as
an **optional dependency**: add the dep, and `mix ash_agent.rules [MODULE]
[--facts JSON | --bundle FILE --facts JSON]` plus `AshAgentTools.rule_sets/0`
/ `evaluate_rules/3` list loaded bundles, describe one (revisions, combining,
content hash, fact schema with absence semantics, rules with predicates), and
**dry-evaluate** — pure, no host state read or written. `AshAgentTools.availability/0`
reports whether the integration is active; without the dep the tools answer
with a structured error naming it, never a crash. Absence semantics are
honored there too: read `overall` before any `compliant`.

On the symbols side, no tooling is rules-specific: a `fact_schema do ... end`
block is a generic Spark extension section, so its entities surface as kind
`rules_fact_schema` in `semantic_search/2` and resolve via name paths like
`MyApp.Rules/rules_fact_schema/status` — use that to find fact names for
semantic edits, and the rules tool to see them in rule context.

## Pin note

Not on Hex. GitHub dependency, and the repository is private:

```elixir
{:ash_rules, github: "lukegalea/ash_rules"}
```

Pin it, and note the CI consequence: hosts (and this repo's own workflows)
need a PAT-configured git rewrite to fetch it.
