# Architecture Decision Records

Each ADR records one fork in the road: what was decided, what the alternatives were, and — most importantly — **what
would have to change for the decision to be reversed**. That last section is what [thesis 6](../manifesto/06-reversibility.md)
demands, and it is the part worth writing carefully.

The manifesto in `../manifesto/` argues the position. These record the specific choices made while implementing it.

## Format

```markdown
# ADR NNNN — Title

- **Status:** proposed | accepted, not built (YYYY-MM-DD) | accepted | superseded by ADR-NNNN
- **Date:** YYYY-MM-DD

## Context
What forced a decision. Include the verified facts, with dates -- ecosystem
claims go stale fast and a reader in a year needs to know what was true when.

## Decision
What we chose, stated so someone can act on it.

## Consequences
What this makes easy, what it makes hard, what it forecloses.

## Reversal
The concrete exit: which files change, and how much work it is.
```

The status starts with one of `proposed`, `accepted`, `rejected` or `superseded by ADR-NNNN`; the index row must start with the
same word. `mix ash_agent.adr --check --contiguous` (run in CI) fails when an index row, a status, a link, an `ADR NNNN`
mention or a `Supersedes`/`Amends` line disagrees with the records. The domain map shows each ADR's status from its record. A reversal inside a record's body is not machine-checkable: when a record's decision changes,
change its status in the same commit.

## Index

| ADR | Title | Status |
|---|---|---|
| [0001](0001-cdm-as-frozen-hybrid-corpus.md) | The CDM is a frozen, hybrid, vendored corpus | accepted |
| [0002](0002-ash-events-over-paper-trail.md) | AshEvents as the audit layer over AshPaperTrail | accepted |
| [0003](0003-attribute-multitenancy.md) | Attribute-based multitenancy plus business-unit hierarchy | accepted |
| [0004](0004-reactor-over-oban-pro.md) | Reactor for transactional orchestration, Oban for durability | accepted |
| [0005](0005-admin-and-a2ui-division-of-labour.md) | ash_admin and ash_a2ui: division of labour | accepted |
| [0006](0006-design-system.md) | daisyUI 5 + Phoenix core_components as the design system | superseded by 0050 |
| [0007](0007-dialyzer-non-blocking.md) | Dialyzer runs, and does not gate | accepted |
| [0008](0008-typed-invertible-legacy-mappings.md) | Legacy mappings are typed expressions with proven inverses | accepted |
| [0009](0009-strangler-and-bpmn-are-first-party.md) | `ash_strangler`, `ash_bpmn` and `ash_decisions` are first-party platform extensions | accepted |
| [0010](0010-meltano-for-ingestion.md) | Meltano for ingestion, Airbyte as the named fallback | accepted, amended (2026-10-12; lands into an Ash resource, not a staging schema) |
| [0011](0011-nango-as-integration-hub.md) | Nango for the provider edge, sync logic stays in Ash | accepted (2026-10-12; Calendar, Gmail, Slack built) |
| [0012](0012-openlineage-and-marquez.md) | OpenLineage as the schema, Marquez as the backend | proposed; dated note 2026-11-19: lineage is kept in-app, a backend is optional and Marquez is dormant |
| [0013](0013-openmetadata-as-catalog.md) | OpenMetadata as the catalog, populated from codegen | proposed |
| [0014](0014-superset-over-metabase.md) | Superset over Metabase for BI | proposed |
| [0015](0015-approvals-stay-in-ash.md) | Approvals and process modelling stay inside Ash | proposed |
| [0016](0016-unleash-for-feature-flags.md) | Feature flags: FunWithFlags, not Unleash | superseded by 0072 |
| [0017](0017-entity-resolution-in-ash.md) | Entity resolution as Ash calculations over CDM resources | proposed |
| [0018](0018-grafana-lgtm-observability-backend.md) | Grafana LGTM as the observability backend | superseded by 0065 |
| [0019](0019-api-versioning-as-presentation-contract.md) | API versioning is a presentation contract, not a schema fork | proposed |
| [0020](0020-tamper-evident-audit-log.md) | The audit log is tamper-evident, by two mechanisms | accepted |
| [0021](0021-control-mapping-is-generated.md) | The compliance control map is generated from the ledger | accepted |
| [0022](0022-audit-log-is-tenant-scoped.md) | The audit log is tenant-scoped by multitenancy, not a special check | accepted |
| [0023](0023-impersonation-is-attribution.md) | Impersonation adds attribution, never reach | accepted (in part) |
| [0024](0024-audit-retention-and-erasure.md) | Audit retention: partition for age, crypto-shred for erasure | accepted (2026-10-12; erasure built; age half built 2026-11-12 as a verified move to archive tables, not partitions) |
| [0025](0025-log-shipping-and-review.md) | Logs ship to the customer's SIEM; review is evidence | accepted for the internal half (2026-11-16, audit events to SigNoz); the customer SIEM half proposed |
| [0026](0026-ai-governance-is-disclosure.md) | AI governance is disclosure, not a second authorization model | accepted, as amended 2026-11-16 (narrowed by 0042) |
| [0027](0027-feel-is-the-expression-language.md) | FEEL is the one expression language, and the engine is adopted rather than written | accepted |
| [0028](0028-decisions-are-dmn.md) | Decisions are DMN, measured against the TCK, in their own first-party package | accepted |
| [0029](0029-process-configuration-is-tenant-data.md) | Process and decision configuration is tenant data, defaulting to a platform baseline | accepted |
| [0030](0030-events-trigger-processes.md) | Events trigger processes through a dispatched cursor, not a handler | accepted |
| [0031](0031-the-legacy-estate-is-projected-not-cut-over.md) | The legacy estate is projected, not cut over | accepted |
| [0032](0032-anonymization-config-is-generated.md) | Anonymization config is generated from the resource declarations | accepted |
| [0033](0033-experience-layer-adoption.md) | The A2UI experience layer is adopted app-wide: experience v2 with the admin catalog | accepted |
| [0034](0034-canvas-dev-surface.md) | The canvas starts as a dev-only object graph with a naked-object inspector | accepted; amended (proposed, with 0081): the model map gives the canvas an audience |
| [0035](0035-compliance-is-projected-from-events.md) | Compliance is projected from events under an immutable rule bundle | accepted |
| [0036](0036-converge-process-triggers-onto-projection-checkpoints.md) | Converge process triggers onto projection checkpoints | accepted |
| [0037](0037-projections-are-host-declared.md) | Projections are host-declared, from a vocabulary the library owns | accepted |
| [0038](0038-models-observe-declarations-decide.md) | Models observe; declarations decide | accepted (2026-09-28); the observe → band → admit path built (verified 2026-10-23) |
| [0039](0039-judgments-are-declared-questions.md) | Judgments are declared questions | accepted (2026-09-28); declared, locked questions built (verified 2026-10-23) |
| [0040](0040-record-dont-recompute.md) | Record, don't recompute | accepted (2026-09-28); the ledger and its replay-safe create built (verified 2026-10-23) |
| [0041](0041-thresholds-are-dmn-earned-by-calibration.md) | Thresholds are DMN, earned by calibration | accepted (2026-09-28); band tables earned by calibration built (verified 2026-10-23) |
| [0042](0042-in-zone-inference-leaving-the-zone-is-a-disclosure.md) | In-zone inference; leaving the zone is a disclosure | accepted; admission built for Gmail/Slack projection (2026-10-12), flow rule not built |
| [0043](0043-automation-authority-is-a-grant.md) | Automation authority is a grant | accepted (2026-09-28); the `ai` actor's bypass removed, the automation principal, its grants and the intersection rule built, no admission grant issued (2026-10-29); amended 2026-11-12: a recipe's standing grant has a requester, the person who published it (ADR 0069) |
| [0044](0044-documents-are-addressed-atoms-evidence-is-an-assertion.md) | Documents are addressed atoms; evidence is an assertion | accepted (2026-09-28); evidence assertions built (verified 2026-10-23) |
| [0045](0045-system-one-in-tooling-is-advisory.md) | System One in developer and agent tooling is advisory | accepted (2026-09-28); the host's advisory standards review built, the tooling package's model tier not built (verified 2026-10-23) |
| [0046](0046-the-declaration-is-the-output-contract.md) | The declaration is the output contract | accepted (2026-09-28); wire-schema contracts built for proposals, the one shared type-to-schema mapping not built (verified 2026-10-23) |
| [0047](0047-learning-produces-proposals.md) | Learning produces proposals | accepted (2026-09-28); person-confirmed proposal records built, and the statistical learner is built since 2026-11-19 (`AshMdm.Tuning` + `AshMdm.Learning`, Gate 0 split discipline per [0096](0096-symbolic-induction-produces-proposals.md)); search learners tracked under 0096 (verified 2026-12-08) |
| [0048](0048-a-judgment-is-a-predicate-over-any-set.md) | A judgment is a predicate over any set | accepted (2026-10-02) |
| [0049](0049-temporal-resources-are-the-validity-substrate.md) | Temporal resources are the platform's validity substrate | accepted (2026-10-06; in progress) |
| [0050](0050-neobrutalism-design-system.md) | A neobrutalism token system, dark by default, replaces daisyUI | accepted |
| [0051](0051-business-events-are-derived-from-the-canonical-store.md) | Business events are derived from the canonical store, into a chained ledger | accepted |
| [0052](0052-self-service-actions.md) | Self-service actions: what a member may do for themselves without a grant | accepted |
| [0053](0053-subject-state-digest-third-axis.md) | The subject-state digest is the third axis: evidence currency, kept on the fact row | accepted (ruling 2026-10-09) |
| [0054](0054-mdm-stewardship-is-system-one.md) | MDM stewardship is System One machinery, not a bespoke product (amends 0017) | accepted |
| [0055](0055-consequential-acts-are-governed-invocations.md) | Every consequential act is one governed invocation | accepted (2026-10-23); the invocation record, `invoke`, the lease, the job handoff, reconciliation and the automation principal built (2026-10-29); approval binding, governed targets and the approval-gated `/mcp` `assign_role` built (2026-10-30); BPMN service tasks through `invoke` built (2026-11-01) |
| [0056](0056-the-ash-agent-package.md) | The agent runtime is a separate public package, `ash_agent`, that the host instantiates | accepted (2026-10-23); the package, its invocation fragment and agent versions built (2026-10-29, 2026-10-31); amended 2026-12-03: bounded agent-to-agent delegation (D6); amended 2026-12-04: a run can carry a mission (0089) |
| [0057](0057-actions-declare-their-effects.md) | Every action exposed to an agent, an editor or a process declares its effects | accepted (2026-10-23); the extension, its verifiers and the host's ACP readers built, the library resolvers and ash_ai annotations not built (2026-10-29) |
| [0058](0058-agent-quality-and-releases.md) | Agent quality is measured in a host Quality domain, and a release is a gated, attested manifest | accepted (2026-10-23; amended 2026-10-31: a certified judgment family may gate); suites and effect-free runs built (2026-11-01); amended 2026-12-04: suite cases become eval-mode missions (0089) |
| [0059](0059-version-number-is-an-optimistic-lock.md) | `version_number` is an optimistic lock; human-only and machinery-only actions narrow the bypasses | accepted; amended 2026-11-13: the check on a constant-projected version is `ash_strangler`'s |
| [0060](0060-localization-through-gettext-and-library-catalogs.md) | Localization through Gettext and library-shipped catalogs | accepted, in progress; amended 2026-12-03: provisional machine translation is the default, with one review queue |
| [0061](0061-judgment-surfaces-ship-with-the-package.md) | Judgment surfaces ship with ash_judgments; a host binds them to its own resources | accepted |
| [0062](0062-planning-proposes-declarations-and-people-commit.md) | Planning proposes; declarations and people commit | accepted — built (Phase 2 landed 2026-11-06) |
| [0063](0063-declared-operations-are-a-package.md) | Declared provider operations are a package (`ash_operations`); the credential registry is the reference | proposed (2026-11-06; registry connector and webhook ingress built) |
| [0064](0064-production-environments-are-a-separate-domain-from-compliance.md) | Production environments are a separate domain from compliance | accepted (2026-11-09; seam built in `ash_compliance`) |
| [0065](0065-signoz-and-glitchtip-observability-backends.md) | SigNoz for traces, logs and metrics; GlitchTip for error triage | accepted (2026-11-12), amended 2026-11-26 with 0086 |
| [0066](0066-sign-in-doors-share-one-standard.md) | Every way in shares one standard: deactivation, token life, salts, lockout, keys, expiring grants, break-glass | accepted (2026-11-09) |
| [0067](0067-a-document-is-a-pure-function-of-recorded-inputs.md) | A document is a pure function of recorded inputs | accepted (2026-11-10) |
| [0068](0068-paper-separates-schema-layout-theme-and-wording.md) | Paper separates schema, layout, theme and wording | accepted (2026-11-10) |
| [0069](0069-a-recipe-runs-on-an-authority-chosen-per-version.md) | A recipe runs on an authority chosen per version; a standing grant is a person's own act | accepted (2026-11-09); built (2026-11-12); amended 2026-11-12: the rows it is decided from are engine-only or written by publishing, and it covers only the diagrams its publisher saw |
| [0070](0070-upstream-first-placement.md) | Upstream-first placement: code goes at the highest layer where it is true; find gaps first, stop at the second use | proposed (2026-11-11) |
| [0071](0071-one-oidc-identity-provider-per-deployment.md) | One OpenID Connect identity provider per deployment, matched to verified accounts only; no provisioning | accepted (2026-11-14) |
| [0072](0072-ash-native-tenant-flags.md) | Feature flags are tenant rows, resolved once into the actor's context; a deployment kill switch; never authorization | accepted (2026-11-14) |
| [0073](0073-secured-columns-are-grants.md) | Secured columns are grants: a column a row grant does not hand over | accepted (2026-11-14), built for reads |
| [0074](0074-signatures-are-a-package.md) | Signatures are a package (`ash_signatures`): a request over hashed document versions, signed in-platform, with providers behind one asynchronous seam | accepted, not built (2026-11-16) |
| [0075](0075-outbound-webhooks-are-a-declared-operation.md) | Outbound webhooks are a declared operation: a signed CloudEvent nudge per audited write | accepted (2026-11-17), built |
| [0076](0076-what-to-ask-is-what-a-requirement-cannot-yet-decide.md) | What to ask is what a requirement cannot yet decide | accepted, built in part (2026-11-18) |
| [0077](0077-a-candidate-is-judged-against-recorded-history.md) | A candidate is judged against recorded history | accepted, built in part (2026-11-18) |
| [0078](0078-values-explain-themselves.md) | Values explain themselves: an address per value, PROV-DM steps and typed gaps, read as the reader (amends thesis 3) | accepted (2026-11-30), built in part |
| [0079](0079-a-proposal-is-fenced-checked-and-remembered.md) | A proposal is fenced, checked and remembered | proposed (2026-11-19) |
| [0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) | What-if is a scenario on the simulation twin, and every act carries its execution context | accepted (2026-12-06), built in part |
| [0081](0081-the-ontology-view-is-derived.md) | The ontology view is derived: a generated overlay keyed by a manifest digest, a backing facet per resource, one dataset name per relation | proposed (2026-11-19) |
| [0082](0082-an-effect-is-an-edit-set.md) | An effect is an edit set: pure previews, a declared write footprint, and the edits in the review packet | accepted, partly built (2026-12-19): footprint and record edits built; file edits, the approval binding and previews are not |
| [0083](0083-an-ontology-facade-is-a-resource-over-resources.md) | An ontology façade is a resource over resources: a computed resource that renames, reads as the viewer and writes through named source actions | accepted (2026-11-30), built in part |
| [0084](0084-eligibility-is-a-conjunct-in-every-grant.md) | Eligibility is a conjunct in every grant: information-flow labels without `forbid_if` | proposed (2026-11-19) |
| [0085](0085-the-domain-map-is-generated.md) | The domain map is generated from `domain-map.json` and domain introspection | accepted |
| [0086](0086-a-journey-is-one-declaration-with-proven-projections.md) | A journey is one declaration, and every projection shows only what a passing run of it recorded | accepted (2026-11-26), built in part |
| [0087](0087-the-platform-base-ships-as-a-package.md) | The platform base ships as a package (`ash_platform`) that the host declares its base, system actors and actor context through | accepted, not built (2026-12-03) |
| [0088](0088-host-applications-extend-the-platform-through-declared-extension-points.md) | Host applications extend the platform through declared extension points: each hard-coded registry reads what hosts declare | accepted (2026-12-04), built in part (2026-12-12): surfaces and doors |
| [0089](0089-missions-goal-bound-agent-work.md) | Missions: goal-bound agent work, judged against `ash_acceptance` criteria by a done-condition | accepted (2026-12-04); steps 1 and 2 built and adopted, suites run as eval-mode missions (2026-12-04); amended 2026-12-04: a prose criterion with no evidence is `insufficient` |
| [0090](0090-ui-elements-come-from-a-permissive-lit-foundation.md) | UI elements for generated surfaces come from one permissive Lit foundation (default Vaadin core), chosen by probe; concepts are borrowed from OpenBridge and the enterprise systems | accepted, not built (2026-12-06) |
| [0091](0091-a-work-surface-is-a-column-layout-declared-on-the-surface.md) | A work surface is a `layout` of two or three columns of existing components; five archetypes are compositions | accepted (2026-12-06) |
| [0092](0092-attention-is-state-and-advice-is-not-command.md) | Attention is stateful records with a lifecycle, never toasts; advice is a recommendation beside a value, never a button | accepted (2026-12-06), built in part (2026-12-12): the read model, its list and the badge |
| [0093](0093-charts-and-graphs-are-catalog-components.md) | Charts and graphs are catalog components: `:chart` (Observable Plot) now; the `graph` increment and process overlays later | accepted (2026-12-06), built in part: the chart component |
| [0094](0094-generative-ui-stays-catalog-bound.md) | Generative UI stays catalog-bound: `AshA2ui.Dynamic` is the single path, the renderer owns adaptation | accepted, not built (2026-12-06) |
| [0095](0095-every-table-shares-one-interaction-contract.md) | Every table shares one interaction contract in the admin catalog's `dataGrid`; hosts write none of it | accepted (2026-12-06), built in part: row 10's sort half next minor |
| [0096](0096-symbolic-induction-produces-proposals.md) | Symbolic induction produces proposals: a pure search kernel over closed IRs, ranked with an out-of-model share, behind Gate 0 split discipline | accepted (2026-12-12) |
| [0097](0097-reactions-are-declared.md) | Reactions are declared: another domain reacts through an Ash signal, and the ADR indexes where each package states its rule | accepted (2026-12-10) |
| [0098](0098-a-forecast-is-an-issued-projection.md) | A forecast is an issued projection, never a fact and never an action: pinned as-known-at cutoff, immutable and reopenable, typed abstention, induction discovers and the runner executes | accepted (2026-12-12) |
| [0099](0099-a-person-reviews-a-criterion-and-never-their-own-approval.md) | A person reviews a mission's criterion, never one they approved: accept met or proposed, waive not known with a reason (never met, never not met), each review an audited record that lapses with the criteria or the next judged run | accepted (2026-12-16) |

Records 0001–0005, 0007–0009, 0020–0023, 0026 (as amended 2026-11-16: a metadata-only call record and the tenant's opt-in at the one model-call guard), 0027–0031, 0033–0037, 0050–0054, 0059 and 0061 are `accepted` and describe code that exists. 0006 is superseded by 0050, and 0016 by 0072. 0049 is accepted and in progress: Phase 0 (PostgreSQL 18) and the System One fact cut-over have landed. 0060 is accepted and in progress (amended 2026-12-03: machine translation ships provisionally and is reviewed through one queue): its phases 1 (ash_a2ui) and 2 (this repository) have landed; the downstream host's phases and CLDR formatting are not built.
0076 and 0077 are `accepted, not built (2026-11-18)`: they extend 0067 and 0068 to the two acts around an issued
document, asking a person only what a requirement cannot yet decide, and measuring a wording or decision-table change
against the documents already issued before a second person admits it. This repository does not issue documents yet,
so both land with document issue.
0078 and 0083 are `accepted (2026-11-30), built in part`; each says in a dated amendment what is built and what is
not. 0078: values explain themselves at an address, through one dispatch, as the reader; the Why page and the
assistant's value form are behind the `ont_why` flag, and that form names no person to a caller outside the zone. A golden person's name and email and a match's score
explain themselves from the master data statements and rule set; a steward reaches them behind `ont_steward_why`.
0083: ontology façades are built in `ash_strangler` with the platform profile here, and a façade's domain may not
authorize less than its source's. 0080 is `accepted (2026-12-06), built in part`: an execution context (`live`, `scenario`,
`eval` or `shadow`) is stamped on audit writes and stated where live work starts, and a process task or a declared
operation call reaches a provider only when it is live; a stub or a typed refusal answers otherwise. Its amendment lists
what is open. 0079, 0081 and 0084 are `proposed (2026-11-19)` and none of them is built. 0082 is `accepted, partly built (2026-12-19)` for the edit shape and the write footprint (the library half is merged as `ash_agent` pull request 90) and for the review packet's `edits` section; its previews stay proposed.
0078–0084 are one set for the ontology work: how a value explains itself (0078, with a dated amendment to thesis 3), the shape every proposal shares (0079), what-if
scenarios and the execution context every act carries (0080), the generated ontology view (0081, with an amendment to
0034), an effect described as an edit set (0082), ontology façades over existing resources (0083), and
information-flow labels as a conjunct inside every grant (0084). 0012 carries a dated note of the same day: lineage is
kept in-app, and a backend is an optional forwarder.
0086 is `accepted (2026-11-26), built in part`. A journey is one declaration (`ash_journeys`) of how one persona
reaches one goal, and its tests, docs pages, in-app guide and evidence are projections of it that may show only what a
passing run of the same version recorded. Built: the declaration and its verifiers, the browser runner in
`ash_browser_tests`, lock and approve (`priv/journeys/journeys.lock.json`, checked in CI), the docs pages
(`docs/journeys/`) and the in-app guide (`/guide <journey>`). Not built: the evidence and figure sinks, the agent
tools and the Cucumber Messages export. It amends 0065: a span links a journey step to its audit rows, and the audit
row is the proof.
0087 is `accepted, not built (2026-12-03)`: the generic platform base moves into the public `ash_platform`
package, the host declares its base, system actors and actor context through it, and no table moves.
0088 is `accepted (2026-12-04)`, built in part: each registry in this application that lists its own resources,
domains, integrations or kinds becomes an extension point that a host supplies entries to, declared on the resource
where the entry is about one resource and as configured modules behind a behaviour otherwise, one registry per change,
with migrations staying with each host. Built: surfaces, groups, menus and doors, with a skin
(`AshEnterprise.Surfaces.Extension`). Not built: every other registry in its table.
0089 is `accepted (2026-12-04)`: a mission is the goal-bound unit of agent work, a public `ash_agent` fragment binding
a goal held as `ash_acceptance` criteria, an envelope, a write scope and an agent version, approved by a person. A
done-condition decides when a run under it is done, agent runs become an `ash_acceptance` evidence source, the judge
stays as behaviours in `ash_acceptance`, and the `Quality` suites become eval-mode missions. It amends 0056 and 0058.
Its first two build steps are built in the packages and adopted here, with suite cases run as eval-mode missions; in-loop
judging and the proof steps are not built.
0090–0094 are the generated-surface set of 2026-12-06: a permissive Lit foundation, the column work surface,
attention as state, catalog charts, and generative UI that stays catalog-bound; 0091 and the chart half of 0093 are
built.
0096 is `accepted (2026-12-12)`. Symbolic induction produces proposals: the pure `ash_induction` kernel (search,
posterior with an out-of-model share, three-valued Bongard separator, checkpoint/resume) and the host's adapters —
Phase 0's `AshEnterprise.Induction.RulesSeparator` and Phase 1's `MappingOps` — with Gate 0, the four-way split
discipline promoted upstream to `AshJudgments.Calibration.Splits` and enforced on the calibration path and the MDM
replay, and the synthesis plan's S1 (refutations recorded, surfaced through the review queue's `:induction_proposal`
kind and the ADR 0076 question route), S2 (decision tables filed as `DmnTableProposal` with the artifact gate), S3
(laws, gate questions and the wake/sleep pass) and S4 (checkpointed research runs) built. Library learning's first
instance mines the tenant's own solution corpus (`Induction.Mining`); resolution spaces (S5) stay deferred behind a
named caller. Amended 2026-12-13: a finished walk is reviewed whole or not at all, a person's verdict on a candidate is
advice, and a refuted candidate is searched for again only by a person's recorded act. It amends thesis 8 (0038): models observe; induction proposes; declarations decide.
0098 is `accepted (2026-12-12)`: its records (`ForecastSpec`/`ForecastRun`/`ForecastReview`), the baseline runner, the three-contender comparison and the earned-coverage claim discipline are built (F1–F3 of the plan; F4, roll-forward, stays gated). A forecast is an issued projection — a `ForecastSpec`/`ForecastRun`/
`ForecastReview` triple whose run pins the as-known-at cutoff, model, runner and judgments and stores a result
or a typed abstention; a working scenario (0080's R1 twin) rebases and is not a forecast; predictive is not
causal and a model's fit is not an authority; the three scores stay separate; v1 does not advance a clock; and
external engines are offline challengers. Amended 2026-12-13: a person reads a run through `CaseForecast` and
`TrackRecord`, which disclose no case that person may not read. The programme plan is [`docs/plans/ash-forecasting.md`](../plans/ash-forecasting.md).
**0038–0047 are `accepted, not built (2026-09-28)`:** the decision is taken and none of it is built. A record with that
status flips to plain `accepted` when its code lands, so `accepted` on its own keeps meaning code that exists.
**0012–0015 and 0017–0019 are `proposed`: none of them is built**, with the exception 0015 below. 0025 is accepted for its internal half (audit events reach SigNoz as log records, 2026-11-16); its customer SIEM half is still proposed and not built. 0010 (ingestion), 0011 (the Nango edge) and 0024 (crypto-shredding) were accepted on 2026-10-12 when a deployment we operate began depending on them, and 0032 (the generated greenmask config) on 2026-11-17 when it was adopted and gated in CI; each one's implementation note says what is built and where it differs from the Decision (0010 lands into an Ash resource rather than a staging schema; 0024's age half was built later as a verified move to archive tables rather than partitions). They are here because a decision is cheapest to reason about — and cheapest to
*reverse* — while the alternatives are still fresh, and because
[thesis 6](../manifesto/06-reversibility.md) asks for the exit before the entrance. Three of them
record an answer that changed under verification, which is the main reason to write them down early.

0015 is the one deliberate straggler: its subject is built and demonstrated, and it stays `proposed`
because the specific negative test it named as its own acceptance criterion has not been written. A
record whose criterion is unmet does not get promoted for being nearly right.

Their sequencing, and the one rule they were all selected against, is [`../ROADMAP.md`](../ROADMAP.md).

0038–0047 are one set for probabilistic "System One" model judgments: 0038–0045 were written together on 2026-09-27
before any code, and on 2026-09-28 they were amended in place and 0046–0047 added. While unaccepted they were amended
rather than superseded, and each amended record says so under its date. A second pass the same day applied the
operator's answers — no hosted instrument, residency-checked admission into a zone, the activating person as author of
record, no novelty framing — and is marked "Amended 2026-09-28 (operator answers)" in each record it touched.
The operator accepted the set the same day ("reviewed doctrine and approve", 2026-09-28), and the acceptance pass
resolved four conflicts with earlier records: the automation principal never bypasses grants although system actors
do; the `ai` system actor loses its bypass; thesis 5's human decision moves to the moment a grant is made
([0043](0043-automation-authority-is-a-grant.md)); and 0042 narrows 0026, which both records now say. From acceptance
on, changing one of them takes an amendment marked as such or a superseding record.
0048 extends the set, and is `accepted` (2026-10-02, on S1-52, Q13): it generalises the path from compliance to any consumer that selects records
(filters, search, segments, standing queries), following the operator's direction the same day that the mechanism
"applies to more than just compliance". It amends none of 0038–0047; it adds a consumer and the rules that consumer
needs (three-valued membership, no inference in reads, scores that order but never decide membership).
[Thesis 8](../manifesto/08-models-observe-declarations-decide.md) argues the position and
[`../plans/system-one.md`](../plans/system-one.md) sequences the work. They are not on the roadmap, and several of their
own decisions are marked pending inside them.

## On the four-section format

Six of the first eight records add sections beyond the prescribed four, and that is sanctioned rather
than tolerated: an ADR that needs a `## Why not X` or a `## Results` section is clearer for having one.
The four are a floor, not a ceiling.

Records 0009 onward add one further mandatory section, **`## Does it consume ActorContext?`**, placed
between Decision and Consequences. Every one of them concerns a tool or package outside the action
layer, and that question is the bar each had to clear — so it is answered in a fixed place, including
where the honest answer is "not yet, and here is what that costs".

## Writing a new one

Number sequentially, never renumber, never delete. A superseded ADR stays in place with its status updated and a pointer
forward — the reasoning that was wrong is often more useful later than the reasoning that was right.

## Correction, 2026-10-23: 0038–0047 are partly built

The paragraph above that says 0038–0047 are `accepted, not built (2026-09-28)` and that "none of it is built" was true
when it was written and is no longer. Each row in the index was checked against the source on 2026-10-23, and the rows
for 0038–0041 and 0043–0047 now say what is built. A row reads plain `accepted` only when all of its record is built,
so every one of these keeps a qualifier. The records' own status lines are left as they were written on 2026-09-28;
this index is where the current status lives.

| ADR | Built | Not built |
|---|---|---|
| 0038 | the path itself: observations in the judgment ledger (`SystemOne.Judgment`), banding against published band tables (`SystemOne.Banding`), admitted facts (`SystemOne.Fact`), person-only verdicts (`SystemOne.HumanVerdict`) | — beyond what the records below list |
| 0039 | questions declared on `Canonical.Task` and `Licences.Dependency`, locked in `priv/judgments/lock.json` | — |
| 0040 | the append-only ledger whose create accepts the answer as input, with cache key, record hash and erasure tombstone (`SystemOne.Judgment`) | the erasure-versus-replay question the record marks pending is still open |
| 0041 | band tables as `ash_decisions` definitions, published only after a person's certification and a compliant calibration run (`SystemOne.BandTablePublication`, `CalibrationRun`, `BandTableCertification`) | — |
| 0043 | the `ai` system actor's bypass is removed and it resolves to an empty context (`Security.Checks.SystemActor`, `Security.ActorContext`); the automation principal (`Platform.AutomationPrincipal`), its role rows (`Security.AutomationRole`), the agent start grant (`Security.AgentStartGrant`) and the intersection rule (`ActorContext.intersect/2`, `Execution.Identity`) | the admission action and its family filter; requesterless work (a recipe published as a standing grant is not requesterless: ADR 0069) |
| 0044 | evidence adjudication over `ash_evidence` documents, recorded as assertions (`SystemOne.Evidence`, `SystemOne.EvidenceAssertion`) | — |
| 0045 | the advisory standards review over this repository's own code, which never fails a build (`AshEnterprise.Standards`) | the `:model` tier and explicit promotion thresholds in the agent tooling package |
| 0046 | decode-time wire schemas, validated after decode, for question proposals (a static schema with no confidence field, `SystemOne.QuestionProposal.Schema`) and filter proposals (derived per call from the declared queryables, `SystemOne.Filter.Schema`) | the one generated type-to-JSON-Schema mapping shared by every consumer |
| 0047 | proposal records that only a person adopts: question proposals, filter proposals and action-item proposals (`SystemOne.QuestionProposal`, `SystemOne.FilterProposal`, `Canonical.Commitments`); since 2026-11-19 also the statistical learner (`AshMdm.Tuning`, `AshMdm.Learning`) with Gate 0 split discipline (see the 2026-12-08 correction below) | general search learners over closed IRs — tracked under [0096](0096-symbolic-induction-produces-proposals.md) |

## Correction, 2026-12-08: 0047's statistical learner is built

The table above says 0047's "not built" column is "optimisers, distillation and other offline learners". That was
true on 2026-10-23 and is no longer. `AshMdm.Tuning` (Fellegi–Sunter weight learning) and
its replay (`AshMdm.Learning` since 2026-12-14) landed with ADR 0047's proposal records on 2026-11-19, and on 2026-12-08 the
four-way split discipline their calibration claims rest on was enforced in code
(`AshEnterprise.SystemOne.Splits`), with a disjoint held-out replay on the MDM proposal path. General search
learners over closed IRs — the remaining sense of "offline learner" — are proposed under
[0087](0096-symbolic-induction-produces-proposals.md), with its Phase 0 adapter built.

0055–0058 record the agent runtime decided on 2026-10-22 and 2026-10-23: one governed invocation for every
consequential act, the runtime as a separate package the host instantiates, a per-action effects declaration, and
agent evaluation with gated releases. The effects declaration and the invocation record are built; the rest is not yet.
0055 and 0056 carry amendments of 2026-10-29: the coding-agent
bridge's approval half moves onto the invocation while its sessions stay separate, ash_ai and req_llm are upgraded
wherever needed, and the package's dependency tree allows one Phoenix edge (ash_ai -> ash_json_api -> phoenix).

## UI foundations, 2026-12-06 (ADR 0090–0095)

The six decisions behind the work-surface layer, recorded together with the
research that produced them
([0090](0090-ui-elements-come-from-a-permissive-lit-foundation.md),
[0091](0091-a-work-surface-is-a-column-layout-declared-on-the-surface.md),
[0092](0092-attention-is-state-and-advice-is-not-command.md),
[0093](0093-charts-and-graphs-are-catalog-components.md),
[0094](0094-generative-ui-stays-catalog-bound.md),
[0095](0095-every-table-shares-one-interaction-contract.md)):
0090 keeps the stock element catalog — the foundation probe
(`scripts/research/foundation_probe.mjs`) tested Vaadin core, IBM Carbon web
components and SAP UI5 against the hard gates and none passed 1–4, so no
external base is adopted; the probe is re-run for OpenBridge on 2027-05-11,
when its current line converts from AGLP to Apache-2.0. 0091 makes a work
surface a column layout declared on the surface, 0092 separates attention state
from advice, 0093 makes charts catalog components (`:chart` is built; graph and
process overlays are later), 0094 keeps generative UI catalog-bound, and 0095
gives every table one interaction contract. 0091, 0093 and 0095 are built in
`ash_a2ui` and adopted in the host, and 0092's read model, list and badge are
built in the host; 0090 and 0094 are accepted, not built. Host adoption: #302; the probe and its verdict: #316.
