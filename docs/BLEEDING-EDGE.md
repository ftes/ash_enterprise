# Bleeding-edge dependencies

Most of this application is built on released Hex packages. Some of it is not. This page lists every dependency that
is not a plain Hex release, why it is not, and how each gets back to one. Read it before you start a new application
from this template, because each of these pieces is yours to carry until it gets back to a Hex release.

Things change in one of three ways:

1. **Forks** of someone else's package, carrying patches upstream does not have yet. These are the real bleeding edge.
   Each one has an upstream it should return to.
2. **Unreleased first-party packages**: our own libraries, public on GitHub but not on Hex yet. They track their own
   `main`.
3. **Host-side workarounds**: code in this application that exists only because a dependency has a bug. Delete each
   one when the bug is fixed upstream.

`mix.lock` pins every git dependency to an exact commit, so builds are reproducible either way. "Bleeding edge" is
about what you are signing up to maintain, not about builds drifting. CI's cold-clone check (the `quick` job) proves every git
dependency can be fetched anonymously.

`test/ash_enterprise/bleeding_edge_doc_test.exs` fails if a git dependency or an `override: true` exists in `mix.exs` or
`mix.lock` without being named on this page. Add the row in the same commit as the dependency.

Facts below were checked on **2026-11-06**. Upstream status goes stale quickly, so check it before acting on it.

## 1. Forks

| Package | Upstream | Our fork (pinned by) | What the fork adds |
|---|---|---|---|
| `ash_events` | [ash-project/ash_events](https://github.com/ash-project/ash_events), Hex 0.8.2 | [lukegalea/ash_events](https://github.com/lukegalea/ash_events), branch `main-no-rollback` (this app, with `override: true`) | Upstream `main`, unreleased, which carries [#113](https://github.com/ash-project/ash_events/pull/113): `record_as_of?` records a temporal write's `as_of` on its event and replay restores it. Needed for audited temporal resources. Plus one commit of ours: a data layer's `{:error, :no_rollback, error}` reaches the caller as an error instead of crashing the action wrapper. |
| `boxic_dmn` | `boxic_dmn` in [koenusz/boxic](https://github.com/koenusz/boxic), Hex 0.3.0 | [lukegalea/boxic_dmn](https://github.com/lukegalea/boxic_dmn) at `6280f2f` (`ash_decisions`; arrives here transitively) | `Boxic.DMN.evaluate_with_trace/3,4`, which returns the matched rule ids and hit policy with the value. This is the provenance a decision's audit trail is built on. It also relaxes the Elixir requirement to `~> 1.18`. Versioned `0.4.0`. |
| `ash_oban` | [ash-project/ash_oban](https://github.com/ash-project/ash_oban), Hex 0.10.3 | [lukegalea/ash_oban](https://github.com/lukegalea/ash_oban) at `1cadb5f` (this app, with `override: true`) | Upstream `main`, unreleased since 0.10.3 (a tenant fix for the actor persister, and thin generated trigger and scheduler workers), plus `default_actor:` on `AshOban.Signals` delivery, so a queued signal listener runs as a declared system actor, and `usage-rules/signals.md`. No lib code here uses `default_actor` yet: this app declares no queued listener. |

### `ash_events`: path back

- **Upstream status:** [PR #113](https://github.com/ash-project/ash_events/pull/113) merged on 2026-11-02 and closed
  issue #103: an event-log option, `record_as_of? true`, adds `as_of` and `as_of_range` attributes, and replay passes
  each event's captured `as_of` back to the action. As of 2026-11-12 the latest release is v0.8.2 (2026-09-19), which
  does not carry it. Upstream `main` needs `ash ~> 3.37`.
- **The gap:** the pinned branch is upstream `main` (`e7679b3e`) plus one commit, the `no_rollback` fix. It has not
  been proposed upstream yet. The fork's earlier 0.7 branch (`temporal-as-of-support-0.7`), with its own as_of
  capture in event metadata, is retired.
- **What moved with it.** The audit event log sets `record_as_of? true`, and its chain (the trigger and
  `AshEvents.Chain.verify/2`) hashes `as_of` and `as_of_range`. `concat_ws` skips NULLs, so rows written before the
  columns existed hash exactly as they did. The archive (`AshEnterprise.Audit.ArchivedEvent`) carries both columns, so
  an archived row still verifies. Events the 0.7 branch recorded keep their `as_of` in `metadata` (still hashed), and
  upstream replay does not read it there. Nothing is backfilled: the table is append-only and hashed, and replay runs
  only in dev and test (`AshEnterprise.Audit.ClearRecordsForReplay` refuses in production), where such an event
  replays at the time it is replayed.
- **The log's notifications now arrive.** Upstream hands the notification of each event row it writes back to the
  action, and the 0.7 branch dropped it. So `AshBpmn.Triggers.Nudge`, the log's notifier, now runs on every audited
  write, and a process whose subscription the nudge can see starts when its event is written, not at the next sweep.
  The sweep is still what guarantees dispatch.
- **Who declares it.** Every one of these has to move:

  | Declared by | Declaration | Blocks a Hex-only build? |
  |---|---|---|
  | this app | fork branch, `override: true` | yes |
  | this app | `ash_agent` pinned at `4c079592` (the merge of [ash_agent#102](https://github.com/lukegalea/ash_agent/pull/102), the run-readings gatherer, an evidence fragment and a span store fragment, after [ash_agent#100](https://github.com/lukegalea/ash_agent/pull/100), the pure rules of a review packet and the four roles as agents, after [ash_agent#99](https://github.com/lukegalea/ash_agent/pull/99), configuration read through `ScopedEnv.get_env/3`, after [ash_agent#97](https://github.com/lukegalea/ash_agent/pull/97), `changes_access?` and `migration?` on an effect and `Scope.migrations/1`, after [ash_agent#96](https://github.com/lukegalea/ash_agent/pull/96), the code revision, policy version and evaluator suite a mission records (`AshAgent.Mission.Pins`, `Approval.shown_digest/1`), after [ash_agent#91](https://github.com/lukegalea/ash_agent/pull/91), the declared write footprint (#90) listing a destroy run as a bulk update as a destroy (`edits`, `AshAgent.Effects.Footprint`), after [ash_agent#87](https://github.com/lukegalea/ash_agent/pull/87), after #86's workspace, tool call, checkpoint and objection fragments) with `override: true` (#349's facets hook, the run's `pause` and `resume`, bounded delegation, fixed refusal codes, how a run is doing, a mission that holds its runs to what was approved, an agent's optional `label`, a person's review of a mission criterion, and a check of a tool's result before the model reads it, merged up to [ash_agent#89](https://github.com/lukegalea/ash_agent/pull/89); `ash_ontology` requires it unpinned, so a full re-resolve refuses the ref/no-ref disagreement) | yes |
  | `ash_judgments` | fork branch, `optional: true, override: true` | yes |
  | `ash_discrete_business_events` | fork branch | yes |
  | `ash_compliance` | `~> 0.8` | no |
  | `ash_events_projections` | `~> 0.6` | no |

  `override: true` exists because one package cannot resolve from both Hex and git. Drop it when nothing declares
  the fork.
- **Steps back to Hex:**
  1. Propose the `no_rollback` fix upstream.
  2. When a release carries #113 and that fix, point `ash_judgments` and `ash_discrete_business_events` at Hex.
  3. Here, replace the declaration with `{:ash_events, "~> <release>"}`. Run `mix deps.update ash_events`, the full
     suite (the audit chain and temporal tests especially) and `mix ash.codegen --check`.
- **Sensitive values: upstream will not take this.** Since 0.8.0 upstream's README says the library does not
  filter `changed_attributes` on `sensitive?`, because replay needs derived secrets such as `hashed_password`
  (commits `ebc0d2b`, `2d7ccb0`, 2026-09-11). Their answer is to encrypt the event log with `cloak_vault`. The fork branch
  `fix/sensitive-changed-attributes` (`806954e`, on top of the pinned 0.7 branch, not merged) applies the `data` rule
  to `changed_attributes`, with a `store_sensitive_attributes` opt-in for attributes that replay needs. Treat it as a
  fork-only patch, not a path back. The durable options are in section 3.

### `ash_oban`: path back

- **Upstream status:** [PR #232](https://github.com/ash-project/ash_oban/pull/232) (draft, opened 2026-12-10) adds
  `default_actor:` to `AshOban.Signals` delivery. The latest Hex release is 0.10.3, which does not carry it. The pinned
  commit also carries the four upstream `main` commits after 0.10.3, so the pin moves back to Hex with the next release.
- **Why `override: true`:** `ash_agent` declares `ash_oban` from Hex (`~> 0.9`), and one package cannot resolve from
  both Hex and git.
- **Steps back to Hex:**
  1. When #232 is released, change the declaration to `{:ash_oban, "~> <release>"}` and drop `override: true`.
  2. Run `mix deps.update ash_oban`, then `mix usage_rules.sync --yes` and regenerate the domain map.
  3. Delete the row above.
- **Watch for:** if the PR is not accepted in this form, compare the released option against the fork's before
  switching.

### `boxic_dmn`: path back

- **Upstream status:** nothing has been proposed upstream yet. No issue or PR exists on koenusz/boxic.
- **Steps back to Hex:**
  1. Propose `evaluate_with_trace` upstream.
  2. When a Hex release carries it, change `ash_decisions` to `{:boxic_dmn, "~> <release>"}`. This app only runs
     `mix deps.update boxic_dmn`.
- **Watch for:**
  - The fork calls itself `0.4.0`. An upstream `0.4.0` would be a different package under the same number. The lock
    pins by commit, so nothing breaks today, but compare contents rather than version numbers when switching.
  - The fork relaxed the Elixir requirement. Check upstream's requirement against this app's Elixir before switching.
- **Runtime note:** `boxic_dmn` validates DMN by shelling out to `xmllint`, so `libxml2` is a runtime dependency (see
  `devenv.nix` and the boot check in `AshEnterprise.Application`). That is true of upstream too.

### Dev tooling forks (not part of the build)

[lukegalea/expert](https://github.com/lukegalea/expert) is a fork of the Expert language server, on branch
`fix/document-symbol-crashes`. It is only used if you point Serena at it (`.mcp.json`,
`docs/research/serena-semantic-edits.md`). Nothing in `mix.exs` depends on it, and a template app can ignore it.

### Hex overrides (no fork)

`assent` is pinned `~> 0.3.2` with `override: true` (added 2026-10-31). `ash_authentication` 4.x, this app's
`~> 4.0`, requires `assent` `> 0.2.0 and < 0.3.0`, and
[EEF-CVE-2026-117656](https://osv.dev/vulnerability/EEF-CVE-2026-117656) (Sign in with Apple callback parameters
overriding verified ID-token claims) is fixed only in 0.3.2, so `mix hex.audit` fails without it. OIDC sign-in
(ADR 0071) runs through it: `AshEnterprise.Accounts.OidcHttp` is its HTTP adapter, and
`AshEnterprise.Security.AuthenticationAudit` reads its errors.

`assent` 0.4 is held back (2026-12-17). It renames those errors, replaces `HTTPResponse.request_url` and removes the
Finch adapter that `ash_authentication` 4.x still defaults to, and no released `ash_authentication` is built for it.
`.github/dependabot.yml` keeps it out of the weekly group (#462).

- **Path back:** `ash_authentication` 5.0 requires `~> 0.4.0` (5.0.0-rc.22 as of 2026-12-16). Move to the first 5.x
  release and `assent` 0.4 in one change, port `OidcHttp` and `AuthenticationAudit` to 0.4, then drop the override
  and the Dependabot ignore.

## 2. Unreleased first-party packages

These are our own libraries. They are public on GitHub, declared as `github:` dependencies that track `main`, and
pinned by `mix.lock`. Updating one is `mix deps.update <name>` followed by `mix ash.codegen --check`, because some
packages add columns to resources this app owns. Most are tier 3 in [thesis 6](manifesto/06-reversibility.md):
confined so that removing one is a deletion, not a refactor.

| Package | Used here for | Git dependencies of its own | Publishable to Hex now? |
|---|---|---|---|
| `ash_strangler` | strangler-fig read model over `legacy.*` (ADR 0009), and facades over canonical resources with their explain hop (ADR 0083) | `ash_provenance` (optional) | after `ash_provenance` |
| `ash_greenmask` | the generated greenmask config for pseudonymised copies (ADR 0032, `greenmask.yml`) | none | yes |
| `ash_operations` | declared provider operations: the credential registry connector and webhook ingress (ADR 0063); pinned by ref `11e18d7` (the tuple `spec` for a spec vendored in another application's `priv` dir) | none | yes: publish to Hex, then bump |
| `ash_open_lineage` | OpenLineage emission (ADR 0012) | none | yes |
| `ash_acp` | Agent Client Protocol adapter | none | yes |
| `ash_rules` | rule IR, fact schemas, evaluator; pinned in `mix.lock` at `d9b1648` (upstream [lukegalea/ash_rules](https://github.com/lukegalea/ash_rules) `main`), which says a rule in sentences (`AshRules.Describe`), removes the standings dispatcher and makes `Standings.run/4` return the events, and whose replay answers by gap as well as overall ([#23](https://github.com/lukegalea/ash_rules/pull/23)) | none | yes |
| `ash_events_projections` | projector engine (transitive, via `ash_compliance`); pinned in `mix.lock` at `61dc02c` (upstream [lukegalea/ash_events_projections](https://github.com/lukegalea/ash_events_projections) `main`), which sends the projector wake after the outermost transaction commits: a write that creates events opens it with `Ash.transact/3`, never `Repo.transaction/1`, and a bulk write to a tracked resource passes `notify?: true` | none | yes |
| `ash_events_chain` | the audit log's hash chain, its verifier and its verified move to the archive (`AshEnterprise.Audit.EventLog`); pinned in `mix.lock` at `8ec4b1d` (upstream [lukegalea/ash_events_chain](https://github.com/lukegalea/ash_events_chain) `main`), which scopes a sandboxed test's chain lock to that test (`scope_locks_to_test_case?`, config/test.exs) so async tests stop waiting on each other | none | yes |
| `ash_evidence` | evidence pipeline records (System One), plus the atomizers and the store loop the demo data ingest through (`AshEvidence.Atomize`, `AshEvidence.Domain.keep_atoms/6`); pinned by ref `db99306` (upstream [lukegalea/ash_evidence](https://github.com/lukegalea/ash_evidence)) | none | yes, once published to Hex: a Hex release, then `{:ash_evidence, "~> <release>"}` |
| `ash_paper` | deterministic PDF documents (the paper kernel): schemas, layouts, themes, the run fragment and `mix paper.lock`; pinned by ref `aceece6` (upstream [lukegalea/ash_paper](https://github.com/lukegalea/ash_paper)) while the API settles | `ash_typst` 0.6.1 from Hex (its two-week age rule waived by Luke on 2026-11-11), `ash_open_lineage` (the pin above) | yes, once the API settles: a Hex release, then `{:ash_paper, "~> <release>"}` |
| `ash_provenance` | the value-explanation contract: addresses, PROV-DM steps, typed gaps and the PROV-O JSON-LD export (ADR 0078); upstream [lukegalea/ash_provenance](https://github.com/lukegalea/ash_provenance) | none | yes |
| `ash_bpmn` | BPMN process engine (ADR 0009), its timer ledger (`AshEnterprise.Bpmn.TimerJob`) and data-driven due dates; pinned in `mix.lock` at `847551f` (upstream [lukegalea/ash_bpmn](https://github.com/lukegalea/ash_bpmn) `main`), which refuses at publish an exclusion that names a field none of the process's known subject resources has (`AshBpmn.Compiler.SubjectFields`; `publish_granted` carries its validation), `AshBpmn.withdraw_task/2`, `AshBpmn.SubjectUnreadable` (a task's record that cannot be read refuses the decision; `AshEnterprise.Bpmn.Outcomes.refusal/2` says so in words), `AshBpmn.ExecutionContext.from_context/1`, `AshBpmn.Changes.StartProcess` and `config :ash_bpmn, :host_lock`, the audit lock the engine takes before its own; `AshEnterprise.Process.DefinitionLoader` implements the optional `resolve/3`, and `AshEnterprise.Platform.Changes.StampCorrelation` reads the context through `from_context/1`. This app declares no `StartProcess` | none | yes |
| `ash_versions` | the version registry the artifact pages read through (`AshEnterprise.Artifacts` implements `AshVersions.Registry`; its entries stay here) and temporal history through as-of reads (`AshVersions.TemporalHistory`); the differs are one `use AshVersions.Differ.Wrapper` line each over the package modules; pinned by ref `1534277` (upstream [lukegalea/ash_versions](https://github.com/lukegalea/ash_versions)) | none | yes, once published to Hex: a Hex release, then `{:ash_versions, "~> <release>"}` |
| `ash_ontology` | the ontology overlay and the model map (ADR 0081): `AshEnterprise.Governance.OntologySource` implements the package's `AshOntology.Source`, `docs/ontology.json` is written by `mix ash_ontology.overlay` and gated by `--check` in CI, and the overlay travels into the release priv the same way the control file does; pinned by ref `4691ce2` until a Hex release | none | yes |
| `ash_planning` | planning kernel: fragments, backend behaviour, IR and validators (ADR 0062) | `ash_open_lineage` | after `ash_open_lineage` |
| `ash_agent` | agent runtime fragments, extension and host behaviours (ADR 0056); upstream [lukegalea/ash_agent](https://github.com/lukegalea/ash_agent); `Execution.Invocation` instantiates the invocation fragment, and `Execution.Mission` the mission fragment with its done-condition (ADR 0089), whose judged stage returns `AshAcceptance.AgentRun.Judged`'s `{:ok, entry}` as is; `AshEnterprise.Lineage.AgentEmitter` is the `open_lineage` emitter its run fragment accepts, behind `config :ash_enterprise, :agent_open_lineage` (off by default), and its `run_facets/1` the run-facets provider (`config :ash_agent, :open_lineage_run_facets`); `Execution.Run` adds the delegation fragment; declared with `ref:` pinned to the merge of [ash_agent#95](https://github.com/lukegalea/ash_agent/pull/95), which adds the journaled call's digests (`Execution.ToolJournal` keys them), after [ash_agent#87](https://github.com/lukegalea/ash_agent/pull/87), which follows [#86](https://github.com/lukegalea/ash_agent/pull/86) (`Execution.Workspace`, `Execution.ToolCall`, `Execution.Checkpoint` and `Execution.Objection` instantiate its fragments), which stacks on the merge of [ash_agent#89](https://github.com/lukegalea/ash_agent/pull/89), after [ash_agent#88](https://github.com/lukegalea/ash_agent/pull/88), a check of a tool's result before the model reads it (no tool here declares one), and [ash_agent#82](https://github.com/lukegalea/ash_agent/pull/82), a person's review of a mission criterion (`AshAgent.Mission.Review`, which `Execution.CriterionReview` instantiates, ADR 0099), after [ash_agent#81](https://github.com/lukegalea/ash_agent/pull/81), an agent's optional `label`, which the missions pages show through `AshEnterprise.Surfaces.ActionName.agent/3`, and [ash_agent#74](https://github.com/lukegalea/ash_agent/pull/74), which holds a mission's runs to its approved scope and approval at every call and gives the mission one account (ADR 0089's 2026-12-16 amendment); the host run facets came with #72, so the mission facet needs no release | none | none planned: the Hex name `ash_agent` belongs to an unrelated project (ADR 0056) |
| `ash_platform` | the platform base (ADR 0087): the base resource builder, the grant union's checks and policy set, the actor context machinery, the system-actor catalogue and the grant machinery (the privilege catalogue's derivation, privileged roles, the operator-only refusal, the privileged-grant stamp, the boot-time privilege sync) and the check that keeps a person's references in their tenant; `AshEnterprise.Platform.Resource`, `AshEnterprise.Platform.TenantReferences`, `AshEnterprise.Platform.SystemActor`, `AshEnterprise.Security.ActorContext`, `AshEnterprise.Security.PrivilegedRoles` and `AshEnterprise.Platform.PrivilegeSync` declare this application's base through it; upstream [lukegalea/ash_platform](https://github.com/lukegalea/ash_platform) | none | yes |
| `ash_signatures` | signing request, signer, event and completion fragments, a provider behaviour and the in-platform and upload providers (ADR 0074); `AshEnterprise.Signatures` instantiates all five, signed in the app | none | yes |
| `ash_compliance` | compliance bundles and findings (ADR 0035), the evidence archive and its verified move (`AshEnterprise.Audit.ArchivedEvidence`), the audit package's OSCAL assessment results, and the forge branch-protection evidence producer (`AshCompliance.Evidence.Producers.GithubBranchProtection`, CC8.1's row in `docs/controls.json`); pinned by ref `1cec687`, the merge of [ash_compliance#72](https://github.com/lukegalea/ash_compliance/pull/72), which refuses a compile that would leave a rule to the order of the rule sets and makes a shared set's next revision retire the one in force; since [#71](https://github.com/lukegalea/ash_compliance/pull/71) such a rule is named (two active sets of one layer that declare it differently, or two active revisions of one shared set: `AshCompliance.Compiler.warnings/1`, the bundle's `warnings` calculation), shown on the bundle page and stored with each rule trial; since [#69](https://github.com/lukegalea/ash_compliance/pull/69) the same rules always get the same hash, whatever order the database returns the rule sets in; since [#68](https://github.com/lukegalea/ash_compliance/pull/68) it has `AshCompliance.Authorship`, the setting that records who wrote a rule set and has somebody else put it into force (`AshEnterprise.Compliance.Authorship` answers); since [#67](https://github.com/lukegalea/ash_compliance/pull/67) it has `AshCompliance.RuleSet.Trial`, the replay under a draft rule set that `AshEnterprise.Compliance.RuleTrial` stores (ADR 0077); since [#66](https://github.com/lukegalea/ash_compliance/pull/66) it has `AshCompliance.WriteScope`, the setting that holds every authorized write to the writer's organization; since [#65](https://github.com/lukegalea/ash_compliance/pull/65) its ruleset editor takes the organization from the host and never from the address; it has `AshCompliance.ReadScope`, the setting that scopes every read of its resources to the reader's organization (`AshEnterprise.Compliance.ReadScope` answers for both); an answer that is not an organization's id reads nothing | `ash_rules`, `ash_events_projections`, `ash_operations` | after those three: publish to Hex, then bump |
| `ash_operations_github` | GitHub's declared operations pack for `AshOperations`: the REST API's OpenAPI document vendored under its `priv` dir at `github/rest-api-description` commit `9fa2dcfc` and pinned by sha-256, the provider's transport (`AshOperationsGithub.Transport`) and the `AshOperationsGithub.Api` resource macro that injects the five read operations (`AshEnterprise.Compliance.GithubApi` uses it); pinned by ref `8f9430a` | `ash_operations` | yes: publish to Hex, then bump |
| `ash_decisions` | DMN decisions | `boxic_dmn` fork | no: needs `boxic_dmn` upstream |
| `ash_discrete_business_events` | business-event ledger (ADR 0051); pinned in `mix.lock` at `e753b56` (upstream [lukegalea/ash_discrete_business_events](https://github.com/lukegalea/ash_discrete_business_events) `main`), which removes the BPMN trigger bridge and names a `:source_record` table to its macro (`AshEnterprise.Mdm.SourceRecord`) | `ash_events` fork | no: needs an `ash_events` release |
| `ash_mdm` | master data: mappings, matching, survivorship merge, and match rules learned from stewards (`AshMdm.Learning`, ADR 0054), including rules over two fields found by the separator search (`AshMdm.Induction.Separate`); pinned in `mix.lock` at `2a92e6a` (upstream [lukegalea/ash_mdm](https://github.com/lukegalea/ash_mdm) `main`) | `ash_discrete_business_events`, `ash_provenance` | no: after `ash_discrete_business_events` and `ash_provenance` |
| `ash_induction` | the symbolic-induction kernel, its own repository now (ADR 0096); tracks the default branch, pinned by `mix.lock` | nothing: zero dependencies | 1.0.0 of the package itself |
| `scoped_env` | configuration reads a test can override for its own process tree (`ScopedEnv.get_env/3` in lib, `ScopedEnv.Test` in tests, `config :scoped_env, process_overrides?: true` in `config/test.exs`), so a test that switches a setting runs async; `AshEnterprise.Brand`, `AshEnterprise.Accounts.Lockout` and `RefuseSelfRegistration` read through it; pinned by tag `v0.1.0` (upstream [lukegalea/scoped_env](https://github.com/lukegalea/scoped_env)) | none (`telemetry`, optional) | yes: publish to Hex, then `{:scoped_env, "~> <release>"}` |
| `ash_judgments` | judgment substrate (System One); tracks the default branch, declared without `branch:` to match `ash_agent_tools` | `ash_rules`, `ash_compliance`, `ash_bpmn`, `ash_decisions`, `ash_provenance`, `ash_acceptance` (optional, no `ref:`, so this lock pins it with no override; its `AshJudgments.Acceptance` is a mission's judge, `AshEnterprise.Execution.Missions.Judge`, and its `AshJudgments.Acceptance.Ledger` records that judge's decisions and verdicts in `AshEnterprise.SystemOne.Judgment`), `ash_journeys` (dev and test only), `ash_events` fork | no: needs both forks gone |
| `ash_agent_tools` | read-only Ash introspection for coding agents, and the code subjects the standards are judged over (dev and test only) | `ash_rules`, `ash_bpmn`, `ash_decisions`, `ash_judgments`, `ash_journeys`, `ash_a2ui` (all optional) | after those six, so after `boxic_dmn` and both forks |
| `ash_journeys` | user journeys declared once (`AshEnterprise.Journeys`): walked by the browser tier (`ash_browser_tests` takes it as an optional dependency for its runner), approved runs locked in `priv/journeys/`, documentation pages and the administrators' manual (a PDF per locale, through `ash_paper`) exported from them; declared with `override: true` because `ash_acceptance` pins it by `ref:` in its `mix.exs` ([ash_acceptance#12](https://github.com/lukegalea/ash_acceptance/issues/12)), so this lock keeps choosing its commit | none (`ash_a2ui` and `ash_paper` optional; the manual needs `ash_paper` at the ref `ash_journeys` pins) | yes |
| `ash_acceptance` | acceptance criteria compiled into a certification candidate over journey evidence, and the certification rules over it: QA review items and decisions, waivers, two signatures, the in-toto statement and the release gate (`AshEnterprise.Quality.Certification`); agent runs as evidence (`AshEnterprise.Execution.Missions.AgentRuns`), whose criteria decide a mission's done-condition and a suite case's verdict (ADR 0089), and the judge behaviours a mission's judged criteria go through (`AshEnterprise.Execution.Missions.Judge`); declared with no `ref:` and no override, as `ash_judgments` declares it (optional, for its acceptance judge) | `ash_journeys`, `ash_rules` (optional) | after those two |


**Path to Hex:** a Hex package can only depend on Hex packages, so publish from the leaves up:
1. The packages with no git dependencies of their own.
2. `ash_compliance`.
3. `ash_decisions`, `ash_discrete_business_events` and `ash_judgments`, which are blocked on the forks in section 1,
   then `ash_mdm` and `ash_agent_tools`. Optional dependencies count: Hex still needs them to be Hex packages.

`ash_agent` is not on this path. It has no git dependencies of its own, but the Hex name belongs to another project,
so it stays a git dependency. Reaching Hex would mean renaming the package (ADR 0056).

As each lands on Hex, replace its `github:` declaration in `mix.exs` with a version requirement and delete its row
here.

**If your app can't carry git dependencies:** each package above has an entry in `mix.exs` that says which part of
this app uses it. Removing a tier-3 package means deleting the directory it is confined to; the ADR named in the
table gives the reversal path.

### Not bleeding edge

`heroicons` is a git dependency because that is how Phoenix ships it: the upstream `v2.2.0` release tag, fetched as
assets (`app: false, compile: false`). It is a release, not a fork.

## 3. Host-side workarounds for dependency bugs

| Workaround | Works around | Remove when |
|---|---|---|
| `AshPlatform.Audit.Changes.RedactSensitive` (8c40d2d; runbook `docs/runbooks/audit-sensitive-values.md`) | `ash_events` builds `changed_attributes` without checking `sensitive?`, so a value a change computes is logged in the clear. The first case found was `User.hashed_password`. | Probably never. Since 0.8.0 upstream documents that it will not filter these and recommends `cloak_vault` (an encrypted event log) instead. Removing this needs either that, or the fork patch described under `ash_events` in section 1 plus `store_sensitive_attributes [:encrypted_*]` on every cloaked resource. Either way, the `ash_cloak` ciphertext must still reach the log, because ADR 0024's crypto-shredding relies on it and `ash_cloak` marks those columns `sensitive?`. |
| `AshEnterprise.SystemOne.JudgedFields.Calculation` writes each mode (`:tri_state`, `:status`, `:reason`) as one flat `cond` instead of nesting the tri-state inside the others (S1-53) | `ash_sql` leaves the literal `THEN` parameters of a `cond` nested inside a `cond` of another type uncast, so Postgres infers them from the outer `CASE` (`varchar`) and Postgrex refuses to encode `true` as text (`DBConnection.EncodeError`). | `ash_sql` casts literal `CASE` branch parameters to their expression type; then `:status`/`:reason` can reuse the `:tri_state` expression. |
| `CalendarEvent.upsert_from_source` names `:updated_at` and `:modified_on` in `upsert_fields` (PROD-47) | `ash_postgres` 2.14.3's temporal upsert (its `upsert_all/6`) sets only the `upsert_fields` on a match; its plain upsert also refreshes update defaults (`touch_update_defaults?`). A new version kept the first write's `updated_at`, and the business event derived from it the wrong `occurred_at`. | The temporal upsert touches update defaults like the plain one. |
| `mix ast.check` resolves a `deps/<app>/...` link in `AGENTS.md` against the path dependency's own tree (`lib/mix/tasks/ast/check.ex`, `path_dep_link?/1`) | `usage_rules.sync` hardcodes `deps/<app>/usage-rules.md` in every link it writes, but a path dependency (`{:ash_enterprise_telemetry, path: "telemetry"}`) has no `deps/` entry — the link 404s in a fresh clone. | `usage_rules.sync` writes the link from the dep's real path (`Mix.Project.deps_paths/0`, which it already resolves for reading the rules). |
| `AshEnterprise.Canonical.Changes.KeepUnchangedVersion` (PROD-47) | The temporal upsert splits the version valid at the write's instant on every match, even when no value changes, and ignores `upsert_condition`, so a replay or a provider re-report adds an identical version per event. The change compares the projected values and returns the current version (`Ash.Changeset.set_result/2`). | The temporal upsert honours `upsert_condition` (or skips identical rows); the sealed fields would still need comparing in the clear, so the change may stay for those. |
| `AshEnterprise.Canonical.CalendarEvent.TemporalCutover` (custom statements; migration `20261022161918`) | Making an existing table temporal, the `ash_postgres` migration generator adds the period and drops the foreign keys touching the table, but leaves the plain `(id)` primary key and the plain unique identity indexes (both refuse a second version), and drops foreign keys from the temporal table to ordinary ones, which are enforceable. | The generator converts an existing table: key, identities, and keeps outbound foreign keys. Then the statements are no-ops on a fresh database and can go. |
| `AshEnterprise.Compliance.FreshnessSweepWorker` calls `AshCompliance.Ownership.Sweep.run/2` itself (ECL-24) | `ash_compliance` compiles `AshCompliance.Workers.EvidenceFreshness` and `ProcessOverdue` only `if Code.ensure_loaded?(Oban)`, but lists Oban as a dev and test dependency only, so in a host Oban need not compile first. Here it does not, and neither worker module exists. | `ash_compliance` declares `{:oban, ..., optional: true}`; then the host can schedule the library's worker per organization. |
| `AshEnterprise.Documents.Paper.Interview.bundle/1` round-trips a requirement's bundle through `AshRules.Ir.encode!/1` and `decode!/1` before evaluating it | An `AshRules` module's `__bundle__/0` keeps the DSL's atom subjects (`:year`), while `AshCompliance.FactBuilder` emits string subjects (`"year"`); evaluated as compiled, no fact ever meets a rule, every rule reads as not applicable and nothing is ever asked. The IR round trip gives the post-compile spelling, as `AshEnterprise.Mdm.QualityProjector.active_bundle/1` does for seeded bundles. | `ash_compliance` L2 lands: a compiled bundle evaluates with the subject spelling the fact builder emits, and `bundle/1` becomes `requirement.__bundle__()`. |
| `Jason.Encoder` for `Ash.ForbiddenField` (`lib/ash_enterprise_web/hidden_field/json.ex`, ADR 0073) | `ash_a2ui` wrote a struct with no `Jason.Encoder` onto the wire as the text `unsupported type: ForbiddenField`, so a secured column read without its grant showed that in a cell. The struct encodes as `null`, as AshJsonApi renders a forbidden field. Since `a40499c`, `ash_a2ui` sends a forbidden field as `null` itself, so on an A2UI surface a hidden value reads as empty, not as hidden. | `ash_a2ui` renders a forbidden field as hidden in a cell and leaves it out of a form's values; then this implementation can go. |
| The `.a2ui-text ol` and `.a2ui-text ul` rules at the end of `assets/css/app.css` (JRN-25) | `ash_a2ui`'s merged-catalog Text draws in the light DOM, and its skin restores headings under a host's Tailwind preflight but not lists, so `ol, ul { list-style: none; padding: 0 }` removed a guide's step numbers. | The `ash_a2ui` pin includes [lukegalea/ash_a2ui#151](https://github.com/lukegalea/ash_a2ui/pull/151), which moves the same rules into the Text skin. |
| `AshEnterprise.Induction.GateOutcomes.mining_xml/1` strips rule `<description>` content and entry `id` attributes from a gate table before the mining model loads it | `boxic_dmn`'s loader discards exactly those bits and records them as fidelity losses, after which every `Authoring.DecisionTable` edit and every `encode_xml/2` refuses the model (`:unsafe_fidelity`) — the gate table could not be mined or proposed at all. The strip feeds mining only; the person's file keeps its provenance, and a proposal renders without the lost bits (the person inserts the mined rule into their own file). | `boxic_dmn` retains rule descriptions and entry `id`s through a load (or offers a loss-tolerant authoring path); then mining loads the file as it stands and the strip goes. |

Add a row whenever this app works around a dependency bug instead of fixing it there. A workaround that is not
listed gets forgotten.

## 4. Vendored third-party artifacts

| File | Source | Pinned | Used by |
|---|---|---|---|
| `priv/quality/inspect/inspect-log-schema.json` | the output of `inspect log schema` (Inspect AI, [inspect.aisi.org.uk](https://inspect.aisi.org.uk/eval-logs.html.md)) | `inspect-ai` 0.3.287, 2026-11-04 | `AshEnterprise.Quality.Interchange.EvalLog.validate/1`, which checks every EvalLog this app exports against its `components.schemas.EvalLog` |
| `assets/vendor/a2ui/a2ui-{web_core-0.18.0,lit-0.17.1,markdown-it-0.2.6,react-0.17.1,agent-0.4.0}-zod4.6823f1c.tgz` | the `@a2ui/web_core`, `@a2ui/lit`, `@a2ui/markdown-it`, `@a2ui/react` and `@a2ui/agent` packages built by `assets/vendor/a2ui/build.sh` from the `zod4` branch of [lukegalea/a2ui](https://github.com/lukegalea/a2ui) at commit `6823f1c9b8d10d5396a9ea7410cdc8d9c5b08a5d`: upstream [a2ui-project/a2ui](https://github.com/a2ui-project/a2ui) main `6f588cb61bc807e4bb9a9fd408b782941514c6cf` plus a port that runs `@a2ui/web_core`'s internals on `zod/v4` | that commit; sha256 `ec69edba...0ea69d99` (web_core), `86f99250...3596b3f0` (lit), `f9a96fd5...bfdf141e` (markdown-it), `9addbd81...718ae67f` (react), `3dfd2dcb...1611d1a6` (agent) | `assets/package.json` (`file:` dependencies): the browser renderer of every A2UI surface |

Inspect makes no compatibility promise for its log format, and this is an OpenAPI document of the whole of its
viewer API, 340 KB of which `EvalLog` is a part. The mapping is one module (`EvalLog`), so a format change is one
place to change. To refresh it, `pip install inspect-ai==<version>`, run `inspect log schema > priv/quality/inspect/inspect-log-schema.json`,
and run `test/ash_enterprise/quality/interchange_test.exs`: it exports a suite run and reads it back, and a version of
the schema that refuses the export fails it. Never parse Inspect's binary `.eval` format natively: convert it with
`inspect log convert --to json` first.

The A2UI tarballs exist because no published `@a2ui` release runs on zod 4. npm's latest (`@a2ui/web_core` 0.18.0)
pins `zod ^3.25.76`, and every zod before 4.6.6 carries GHSA-mrhx-c7xc-m3w5, which is reachable through web_core's own
validation of agent payloads; the `zod/v3` entry point inside zod 4 keeps the old behaviour, so it would only quiet the
scanner. The fork is upstream main `6f588cb` plus a port, proposed upstream as
[a2ui-project/a2ui#4884](https://github.com/a2ui-project/a2ui/pull/4884) (issue
[#2160](https://github.com/a2ui-project/a2ui/issues/2160), tracker #4192): web_core's schemas are
built with `zod/v4`, `zod` is a peer dependency (`^3.25.76 || ^4.6.6`), and catalogs authored with zod 3 or zod 4 are
both accepted. The packages are built with upstream's own `prepare-publish` transform (so
`@a2ui/web_core/catalogs/basic/v1` and the other subpaths resolve as they do from npm), tests left out, and every
`@a2ui` dependency and peer dependency pinned to the exact build made together. `assets/package.json` has no
`overrides` entry for `@a2ui/web_core`: all three `@a2ui` packages are `file:` dependencies, so npm resolves one copy.
`zod` is `^4.6.6` and `lit` is `^3.3.3`. **Path back:** the first `@a2ui` npm release on zod 4.6.6 or later (it must
also accept the 1.0 envelope keys `@checks`, `@accessibility` and `@catalogId`). Then set the npm versions in
`assets/package.json`, delete `assets/vendor/a2ui/`, run `npm install --prefix assets` and rebuild with
`mix assets.build`. Read upstream's changelog, not just the version number.
