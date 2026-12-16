# ash_compliance usage rules

_Rules for working with the ash_compliance library, for humans and agents
alike._

## The two planes

The **control plane** — `Catalog`/`CatalogVersion`, `Control`/`ControlRevision`,
`Profile`/`ProfileRevision`, `RuleSetRevision`, `TenantPolicySet`,
`PolicyOverride` (waivers), `ControlMapping` — compiles, through a declared
layering scheme (the six-rank `AshCompliance.Layering.Default` unless the
host passes its own), into the immutable `PolicyBundle`. The **data plane** is
what evaluation produces: `Finding` rows projected from the event log (the
"now"), append-only `ComplianceEvaluation` records (the auditor's "why"),
and immutable `EvidenceArtifact` references. The two planes are wired together
by the bundle hash and by nothing else.

## The architectural line

> **Every finding and evaluation pins the bundle that produced it.**

Never evaluate a tenant's compliance against a bundle you constructed by
hand: compile it, activate it, resolve it through the projector's `:bundle`
MFA. The hash on a finding must be traceable to an active `PolicyBundle` row
— that is the audit trail.

## Rules

1. **Only bundles evaluate.** `RuleSetRevision` rows hold `rules_json`, but
   nothing evaluates a revision directly: the lifecycle is draft → validate →
   approve → activate (only `:active` revisions participate in compilation),
   then `compile_policy_bundle` → `activate_policy_bundle`. Activation is
   validate-before-activate — the stored JSON must pass `AshRules.Ir.decode/1`
   in full before it can go live. Revisions are immutable: every save drafts
   a *new* revision; nothing already live is ever overwritten.
   `RuleSetRevision` is a temporal resource: each lifecycle update splits its
   period, so an `as_of:` read answers which status held at T. `activate`
   takes an optional `effective_at` argument to future-date the activation.
   Two revisions of the same `(organization_id, name)` cannot be active at
   overlapping instants — the database rejects the second activation; retire
   the old one first. (Global revisions with `organization_id: nil` are not
   covered by that constraint.) `TenantPolicySet` is period-versioned the same
   way: `set_revisions` and `set_active_bundle` split its period, and
   `tenant_policy_set(org_id, as_of: t)` returns the set that held at `t`.
   The compile itself reads the current set.
2. **The precedence is declared, never improvised.** A layering scheme is a
   module implementing `AshCompliance.Layering`: ordered layers (outermost
   first), each layer's permitted operations and their reach (`add`,
   `tighten`, `exclude`, `refine`, `waive`, `replace`, `parameterize`),
   protected operations, an optional required `scope_key`, and the
   precedence semantics. It is passed explicitly to
   `AshCompliance.Compiler.compile(scheme: ...)` or
   `AshCompliance.Compiler.resolve/3` — there is no application-env switch,
   because one host may run several schemes. With no `:scheme` the compiler
   uses `AshCompliance.Layering.Default`, the six ranks, lower rank winning on
   conflict: `:global_non_waivable` > `:global_mandatory` >
   `:profile_refinement` > `:tenant_strengthening` > `:approved_override` >
   `:tenant_supplement` (`AshCompliance.Compiler.Layer` answers from it).
   There, non-waivable global rules cannot be waived or replaced by anything;
   a waiver may target any other layer but rides at the override rank, so it
   never outranks its target; a replacement may only displace tenant
   supplements. Whatever the scheme, a `tighten` must be strictly stronger, a
   scoped contribution applies only where its scope matches the resolution
   context (so an inner removal never narrows an outer read), and the
   compiler refuses overreach rather than applying it. Do not add "just this
   once" layer jumps, caller-supplied orders, or inheritance shortcuts. If a
   layer's permissions are wrong for a program, change the design document
   (`documentation/topics/layering-and-combining.md`) first and the scheme
   second — a new scheme module for a new program, never an edit to
   `Layering.Default` that moves existing bundles.
3. **Waivers are bounded, approved and offset.** `expires_at`, `approver`,
   `requested_by` (a different person from the approver, decided by
   `Processes.SeparationOfDuties`) and
   `compensating_controls` (at least one) are validation-enforced. Expiry is
   evaluated against the *compile clock*: an expired waiver is excluded from
   resolution entirely, so a waiver lapsing returns its rule to the effective
   bundle without any action being taken. That is a feature, not a bug to
   suppress. `PolicyOverride` is a temporal resource (period attribute
   `valid_at`): `starts_at` and `expires_at` are **create arguments** that set
   the period and read back only as calculations over it — there are no
   stored columns to write. A future `starts_at` future-dates the waiver
   (invisible to reads and compiles until that instant, no scheduler). The
   database rejects a second waiver whose window overlaps one already granted
   for the same organization, rule and subject scope (`WITHOUT OVERLAPS`);
   successive, non-overlapping windows are fine.
4. **The finding is the now, the evaluation is the decision.** `Finding` is a
   projection on the grain `[organization_id, control_id, subject_type,
   subject_id]`; `ComplianceEvaluation` is create-only — never updated,
   corrected or deleted. A wrong evaluation is superseded by the next one.
   Never mutate evaluation rows, never fold them into the projection, never
   skip recording one.
5. **Grain changes are migrations.** The finding grain is the identity of
   every projected row; changing it invalidates projections and histories.
   Bump the projector name (blue/green) instead of drifting the grain.
6. **Unknown never becomes compliant.** Do not feed placeholder facts to
   silence `:unknown` findings; fix the fact pipeline or the absence
   semantics. The property lives in `ash_rules` and this package preserves it
   end to end.
7. **Call through `AshCompliance.Domain`.** Every public action is a code
   interface there (`draft_rule_set_revision/2` ... `record_evaluation/2`,
   `active_policy_bundle/2`, the bundle compile/activate/retire lifecycle,
   the OSCAL reads) — hosts and this package's own internals call those,
   never raw `Ash.create!`/`Ash.Query` pipelines.
8. **No API layer.** The package ships resources, actions, the compiler, the
   projector and the editor. Do not add JSON:API/GraphQL surfaces here; the
   host owns exposure, and `authorize?:`/`actor:` thread through every domain
   interface. A host with tenants sets `config :ash_compliance, read_scope:
   MyApp.ComplianceReadScope` (an `AshCompliance.ReadScope`): every authorized
   read is then filtered to the actor's organization and the shared rows.
   Without it the plain `:read` returns every organization's rows. It sets
   `write_scope:` too (an `AshCompliance.WriteScope`; the same module will do):
   every authorized write is then held to the actor's organization, and a write
   with no actor is refused, so seeds and jobs pass `authorize?: false`. Without
   it, check the organization before you call a write for an actor, and never
   leave `organization_id` out of a tenant's row, which shares it with all.
   `authorship:` (an `AshCompliance.Authorship`) has `activate` refused to
   everybody who wrote the revision, `authorize?: false` or not: pass
   `based_on_id` when you draft from another revision, give seeds and jobs an
   actor the module answers `:system` for, and show
   `AshCompliance.Authorship.refusal/2` before the button.
   `ApprovalAttempt` and `PolicyOverride` stand as an approval on record, so
   they refuse every write from an actor. Write them through
   `Processes.Approval`/`Processes.Gate`, or from your own authorized action
   with `authorize?: false`. An attempt's `outcome` is never an input: the
   row asks the separation-of-duties decision itself.
9. **Never emit from a projection op.** Projectors replay events on rebuild
   and reset, so an emit would fire again for every replayed event. A
   projector writes its own projection rows and nothing else. To react to a
   finding, read it from the projection or listen on the action that produced
   the event.

## Host wiring checklist

In order, before the first compile of a host that uses this package:

1. **Meet the floor.** PostgreSQL 18 with the `btree_gist` extension,
   `ash ~> 3.34` and `ash_postgres ~> 2.14`. `PolicyOverride`, `CatalogVersion`,
   `ControlRevision`, `RuleSetRevision`, `ProfileRevision` and
   `TenantPolicySet` are temporal resources: the `temporal` DSL needs those
   Ash versions, and their keys and identities become `WITHOUT OVERLAPS`
   constraints, which need PostgreSQL 18 and `btree_gist`. Declare
   `min_pg_version` 18 and `btree_gist` in the host repo's
   `installed_extensions` (the test repo, `test/support/test_repo.ex`, shows
   both).
2. **Set the repo in `config/config.exs` — before deps compile.** Resources
   bind `@repo Application.compile_env(:ash_compliance, :repo,
   AshCompliance.TestRepo)` at *compile time*
   (`lib/ash_compliance/resource.ex`; `Finding` repeats it). The default is a
   test-only module: build without the config and every resource silently
   compiles bound to `AshCompliance.TestRepo`, which does not exist in your
   release. `table_prefix` resolves the same way (default
   `"ash_compliance_"`). A runtime `AshCompliance.repo/0` also exists, but
   the compile-time binding is the one that bites.
3. **Register the domain.** Add `AshCompliance.Domain` to the host's
   `ash_domains` (or expose the same code interfaces from a host domain).
4. **Port the migrations.** The suite's `priv/test_repo/migrations` is the
   reference schema for the `ash_compliance_*` tables (plus the projector
   engine's tables); generate or port them into the host's migrations.
5. **No organizations? Use the single-org constant.** Tenancy here is an
   explicit `organization_id` attribute on every row — deliberately not Ash
   multitenancy, so shared catalogs (`organization_id: nil`) stay joinable.
   Org-less hosts mirror the clinic-demo pattern: a module attribute UUID and
   `def organization_id, do: @org`, passed everywhere.
6. **The guard path is sync-only.** Reading the active bundle and evaluating
   it needs no Oban, no projector, no supervisor. Oban is a dev/test-only dep
   here. Add `AshEvents.Projections.Supervisor` to the tree and register a
   projector only when you want findings projected from an event log; test
   the projector synchronously with `AshCompliance.Testing.drain_sync/3`
   (it folds events inside the caller's transaction, outside the async
   Server).

## The guard pattern

Same shape as the `ash_rules` guard pattern (build facts about the
transition, decode the *activated* bundle, evaluate, block on
`[:noncompliant, :unknown, :error]`, inert when no bundle is active, fail
closed when one cannot be evaluated) plus this package's audit half: on a
pass, `record_evaluation/2` runs **after the transaction, best-effort** — a
failed audit row is a logged warning, never a veto of a transition that
legitimately passed. Reference implementation:
`ClinicDemo.Scheduling.Changes.ComplianceGuard` in the clinic-demo host.

To *show* status instead of enforcing it, call
`AshCompliance.status_for(record, organization: ..., fact_builder: ...)`. It
runs the same evaluation against the active bundle and writes nothing (no
audit row). It returns `{:ok, %AshCompliance.Status{}}` with an overall
`status`, one `AshCompliance.Status.Verdict` per rule (`rule_id`, `severity`,
`gap`, `status`, `message`), the bundle hash and revision, and the missing
facts; `AshCompliance.Status.message/1` renders the guard's refusal text. No
active bundle is `{:error, :no_active_bundle}`, not compliance. Facts come
from the host through the `AshCompliance.FactBuilder` behaviour (a module, a
`{module, function}` pair, a capture, or the record's own module when it
implements the behaviour); `:facts` passes triples directly. Options other
than `:organization`, `:bundle`, `:facts` and `:fact_builder` reach the
builder, so the guard's `transition_to` works the same way here.

Fact names are strings. A builder emits `{"appointment", "has_notes", true}`;
an atom predicate or `:atom` value is accepted and converted, but never write
code that turns a string from outside into an atom to build a fact. Results
spell names as strings: match `missing_facts` on `{subject, "has_notes",
value}`, not `:has_notes`, and expect an `:atom` fact's value as a string.

`:bundle` takes a stored `PolicyBundle` or an `AshRules.Ir.Bundle`. An IR
bundle is normalised to the stored spelling before evaluation, so pass
`MyRules.__bundle__()` as it is: do not round-trip it through
`AshRules.Ir.encode!/1` and `decode!/1` first. The bundle hash and revision
do not change.

To drive an interview off an `:unknown` status, call
`AshCompliance.status_questions(status, bundle)` (`AshCompliance.Status.questions/2`)
with the same bundle. It returns `{:ok, entries}`, one string-keyed map per
(rule, subject, predicate) for each absence declared `missing: :unknown` that
an unknown rule probes: `"rule"`, `"message"`, `"evidence"`, `"subject"`,
`"predicate"`, `"question"` (the fact's schema description). Do not filter
`missing_facts` yourself. An empty list never means compliant: keep treating
`:unknown` as blocking.

## RulesetEditorLive

`use AshCompliance.Web.RulesetEditorLive, domain: ..., organization: ...,
actor: ...` mounts the operator editor: `:domain` is required;
`:organization` is an MFA or literal, and then the only source of the
organization: no parameter overrides it. Without it, the editor takes the
route's path parameter `:organization_id` (never the query string), and the
host must check that the person belongs to it. Neither raises at mount. Only
that organization's revisions open. `:actor` is an optional MFA threaded through
with `authorize?: true`. The editor edits **structured facts and rules** —
rows for {name, type, one_of, missing semantics} and {name, id, severity,
when_requires/fails_when triples, outcome, gap}, `$name` for a variable —
serialized through `AshRules.Ir.encode!` on save. There is no raw-DSL text
field: what the operator cannot say in the form, the engine cannot be handed.
The toolbar is the lifecycle 1:1 — Draft → Validate → Approve → Activate →
Compile bundle → Activate bundle — each button a thin form over the domain's
own code interface (all hidden forms, so tests drive the whole lifecycle
with `render_submit/2`, no browser). Validate renders the verifier's
diagnostics inline; a rule set that does not verify stays draft.

## Comparing revisions

`AshCompliance.RuleSet.Diff.diff(old, new)` compares two rule set revisions
over the bundles they pin (`rules_json`), never the JSON text. It returns
`{:ok, changes}`, where each change is a plain map (`aspect`, `kind`,
`subject`, `option`, `from`, `to`) in one of `aspects/0` (`:layer`, `:rules`,
`:facts`, with English labels for the host to translate). A revision whose
bundle does not decode returns `{:error, :unreadable_bundle}`: show that as a
failure, never as "no changes". An empty list is not identity either: compare
`content_hash` for that.

## Trying a draft against recorded evaluations

`AshCompliance.RuleSet.Trial.run(candidate, evaluations, events:, bundles:)`
answers recorded evaluations again under `candidate` and gives one case per
control whose answer it compared, with a `kind`:

- **Compile the candidate with `:candidate`.** `AshCompliance.Compiler.compile(
  organization_id: org, candidate: draft)` is the bundle the organization would
  have with the draft active. Never compare with the draft's own rules alone:
  profile refinements and waivers decide too.
- **Read the control, not `outcome`.** An evaluation's `outcome` is the whole
  bundle's. A subject that fails one control hides a second failure there.
- **Only `:unchanged` means unchanged.** `:unreproducible` and `:failed` are in
  `flips/0` because nobody can say the answer stays. A `nil` `severity`
  means that no rule is filed under the control: unknown, not low.
- **Load everything it asks for.** An event or a bundle you do not pass makes
  its evaluations `:unreproducible`. State a cap on what you read.
- **Compare bundles with `rules_hash/1`.** `content_hash` covers the manifest
  revision too, so the same rules compiled at two moments can differ in it.
- **The order of a compile is stated, not the database's.** Rule sets go by layer,
  then shared before own, then name; overrides by approval. Two sets of one layer that
  declare the same rule are settled by name, so give the rule one home instead. A
  `ContributionSource` of your own sorts what it reads.
- **Show what the order chose.** Two active sets of one layer that declare one rule
  differently, and two active revisions of one shared set, still compile, and nobody
  chose which applies. `AshCompliance.Compiler.warnings/1` (the options of `compile/1`,
  so a trial passes `candidate:`) and the public `warnings` calculation of a
  `PolicyBundle` (or `AshCompliance.Compiler.bundle_warnings/1`) name each of them, with
  the rule and the rule sets (`AshCompliance.Compiler.Warnings`). Show them on the trial
  and the bundle page; each carries `term` and `value` with no words of their own, for a
  page in any language. Sets that declare the rule alike, and a stricter layer replacing
  it, give none. A later release refuses the compile instead, so put each case right.

## Agent integration

`ash_agent_tools` has **no compliance-specific tool**: its optional
integrations are `:ash_rules` (the rules dry-evaluation tool),
`:ash_state_machine` (the transitions tool), `:ash_bpmn` (the process tools)
and `:ash_decisions` (the DMN decision tools) — check
`AshAgentTools.availability/0` for what is active in a given host. This
package's resources are ordinary Ash resources, so agents reach them with
the generic tools: `describe_resource`/`describe_action` for the action
contracts, `semantic_search/2` and `context/3` to find and edit them, and
the `ash_rules` tool to dry-evaluate a bundle before proposing a revision.
(Note for agents: the DSL-level rule set a host edits *in the editor* is
data — propose changes as new revisions through the domain interfaces, never
by rewriting `rules_json` in place.)

## Declaring environments and controls

Two Spark extensions, one direction of dependency. `AshCompliance.Boundary`
declares `:production` and `:non_production` environments and their resources
and knows nothing about audits; use it alone with
`use AshCompliance.Boundary.Production`.
`AshCompliance.Boundary.Controls` adds `audited_environments` and `control`
links and reads those facts. `use AshCompliance.Boundary.Declaration` includes
both. Never reference the controls from the production modules. Run
`mix ash.codegen` after any change and commit the JSON; `--check` gates CI.
See `documentation/topics/boundary.md`.

## Pin note

Not on Hex. GitHub dependency, and the repository is private:

```elixir
{:ash_compliance, github: "lukegalea/ash_compliance"}
```

`ash_rules` (itself a private GitHub dep) arrives transitively — one PAT
covers both, but CI needs the git rewrite configured before `mix deps.get`
(see this repo's workflow's "Give mix access to private git deps" step).

## The evidence archive

Build the archive on your own resource with `use AshCompliance.Resources,
{:evidence_archive, table: ..., repo: ...}` after `use Ash.Resource`, add your
read policy, set `config :ash_compliance, evidence_archive: ThatModule`, and run
`mix ash.codegen`. Never write to the archive or delete from the hot table
yourself: call `AshCompliance.Ownership.Retention.archive/1` and `purge/1` from
your scheduled job with your own `:hot_days`, `:purge_after_days`, `:archive_run`
and `:actor`. Read evidence with `AshCompliance.Ownership.Evidence.for_control/3`,
not `Domain.evidence_for_control/3`, whenever the question covers a period: only
the former includes archived artifacts. The newest artifact per organization,
control and collector always stays hot.

## OSCAL assessment results

Build an auditor's package with `AshCompliance.Ownership.Package.sections/4`
and `AshCompliance.Oscal.AssessmentResults.build/2`. Check who may export, and
for which organization, before calling `sections/4`: it reads with
`authorize?: false` by default. Pass your control file as `controls_file:` and
anything the compliance plane cannot observe (an audit-log verification,
review tasks) as `extra_observations:` / `extra_findings:` plain maps. Never
post-process the document to say `satisfied`: an attestation is the auditor's.
A host finding's `reason` is `:fail` or `:other`; anything else raises.
Test the document you publish with `AssessmentResults.validate/1` (`:ok` or
`{:error, errors}`), extras and any post-processing included: `build/2` checks
an extra's shape, not OSCAL's rules for its values (property names are tokens).
`validate/1` needs the optional `{:jsv, "~> 0.26"}` dependency and raises
without it.

## OSCAL control mappings

Read a mapping collection between two frameworks with
`AshCompliance.Oscal.Mapping.parse/1`, and follow it with `targets/2` (from a
source control) or `sources/2` (to a target control). Keep the document in your
own repository and pin its `sha256`; the package stores nothing. A mapping
relates requirements; it never makes one control's evidence count for another.
That decision stays in your code, per relationship. Validate the document with
`Mapping.validate/1` (needs `jsv`).
When you re-import a revised mapping, compare it with the one you hold using
`Mapping.diff/2` (two documents in, a sorted list of changes out) and revoke
any approval made against a pair it reports as changed or removed. It refuses
a collection that states one pair twice; do not pick one yourself.

## Evidence producers and the control-file check

`mix ash_compliance.controls.check` passes a producer that merely exists.
Turn on the real test with `--require-producer-proof` (or
`require_producer_proof: true` to `Ownership.Check.run/2`): each `module:` or
`mix:` producer must export `evidence_controls/0` returning the criterion ids
it records evidence for. Add the function in the same change that makes the
producer call the evidence writer, then keep the flag on in CI. A `file:`
producer is never proven.

Proof that lives where a module cannot declare it gets a scheme of its own,
not a stand-in module: implement `AshCompliance.Ownership.ReferenceScheme`
(`resolve/2` and `proves_producer/2`, answering from what is compiled or on
disk, never a database) and configure it with
`config :ash_compliance, reference_schemes: %{"name" => MyApp.Reference}`.
Rows then name `name:value`, and the check and its task resolve it. The
built-in `module:`, `mix:` and `file:` cannot be replaced. A freshness waiver silences only with a requester
different from its approver and a window of at most 90 days.

A producer that can run outside production passes `environment_class:` to
`Evidence.record/4`, in the Boundary's terms (`:production` or
`:non_production`). The sweep never counts a `:non_production` artifact, so
never mark a test or staging run `:production` to make a control fresh.

A producer that files a finding when its own run fails sets the finding's
`producer` to the collector its artifacts carry, and resolves the finding when
a later run passes. While the finding is open and `:noncompliant`, the sweep
counts none of that producer's evidence for the control, so an earlier pass
never outlives a newer failure. Do it with `AshCompliance.Evidence.Failure`
(below), not with your own `upsert_finding_grain` calls.

## Evidence producers and the runner

A producer that reads a machine-readable source (a scanner report, an agent's
results log, a forge's API) implements `AshCompliance.Evidence.Producer`:
`producer/0` (the collector name, as the control file row spells it),
`evidence_controls/0` (every criterion it may record for), `collect/1` (one
result per scope: `%{scope:, checks: [%{id:, status: :pass | :fail, criteria:}],
collected_at:}`; it never writes), and optionally `scope?/2` (whether a scope
belongs to it). Call `AshCompliance.Evidence.Runner.run(producer, org,
config: ..., production_scopes: [...])` from your own scheduled job; do not
record a producer's results yourself.

- **Declare production.** Only scopes you pass in `:production_scopes` (and,
  when the producer implements `scope?/2`, that it owns) are `:production`.
  Everything else is recorded `:non_production` and never counts. Never list a
  sandbox or test scope to make a criterion fresh.
- **Implement `scope?/2`** for any producer whose scopes you declare. The runner
  then opens an `evidence_producer_scope_missing` finding for each owned
  production scope that reported nothing, so one healthy scope cannot keep a
  criterion evidenced alone, and it refuses to count a result for a scope the
  producer disowns.
- **Return only verdicts you observed.** A check with a status other than
  `:pass` or `:fail` is dropped, and a criterion outside `evidence_controls/0`
  is never recorded. Never map "skipped" or "not applicable" to `:pass`.
- **Declare a compensation, do not assert one.** A failed check may carry
  `compensation: %{checks: [ids], review_by: ~D[...], reason: "..."}`. The
  runner evaluates it: the check is recorded `:compensated` only while every
  named check is a `:pass` in the same result and the date has not passed.
  Never return `:compensated` yourself; it is derived. A compensated criterion
  reads `:compensated`, never `:evidenced`, and a lapse is a failure again.
- **Errors are errors.** Return `{:error, reason}` when the source cannot be
  read. The runner records nothing for an error, a raise, a throw, an exit, an
  unexpected return or a malformed result (a scope returned twice included),
  so the criterion goes stale and reads unknown.
- **Writes fail closed.** The runner opens every finding, then records every
  artifact, then resolves earlier findings, and stops at the first failed
  write. Do not reorder this in a wrapper.
- **Do not parse the gaps' prose.** Match findings on
  `Runner.subject_type/0`, `Runner.check_failed_gap/0` and
  `Runner.scope_missing_gap/0`.

The GitHub branch-protection producer
(`AshCompliance.Evidence.Producers.GithubBranchProtection`) is the forge-side
instance of this contract. Its config keys:

- `:operations` (required): the host module declaring the GitHub reads (an
  `AshOperations` resource using `AshOperationsGithub.Api`). A collection
  without it is refused `{:error, {:invalid_config, _}}` before anything is
  read.
- `:repositories` (required): `["owner/name", ...]`; each is the scope
  `"github:owner/name"`, so `scope?/2` needs no declaration in the host.
- `:min_approvals` (default 1) and `:compensating_control`: `min_approvals: 0`
  is for a deployment whose forge cannot require an approving review (one
  maintainer) and needs the written compensation — a `reason`, the
  `controls` of this producer it rests on (each must be enforced on the same
  branch), and a `review_by` date. The compensation is a declaration, not a
  verdict: `review_required` still fails, and its detail says whether the
  compensation holds.

A scope the forge will not answer about (no access, not found, rate limited, a
network error) is a provider error, never a failure of the sweep: that scope
records one `:unknown` check the runner drops, so the criterion reads unknown
and the usual finding opens, and every other repository still records. Anything
the producer cannot *parse* (a bypass list that is missing or unshaped, a rule
that names no ruleset) fails the whole collection: bypass unknown is never read
as bypass absent. It needs a token that can read the repository's
administration settings.

A producer that does not fit the runner (a test run reported once, an
integrity job) uses `AshCompliance.Evidence.Failure.open/2` when its check
fails and `Failure.resolve/2` when a later one passes, at a grain of its own
choosing. Both default to `authorize?: false` as trusted machinery; pass
`:actor` and `authorize?: true` when acting for a person.
