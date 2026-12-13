# Ash Enterprise

A reference Elixir/Ash application: a base template for enterprise software —
ERP, workflow management, line-of-business systems — with an opinionated answer
for every cross-cutting concern, and a repeatable process for growing the domain
model over time.

**The argument is in [`docs/manifesto/`](docs/manifesto/00-index.md). The code is
the evidence.** Several things here look unusual on purpose; the reasoning is
written down.

**The capstone is published:** a vet-clinic demo carved from this tree, showing
agents reading an Ash codebase instead of grepping it —
[`lukegalea/clinic-demo`](https://github.com/lukegalea/clinic-demo), with its
story and evidence index in [`docs/capstone/storyline.md`](docs/capstone/storyline.md).

## The thesis

> The cross-cutting concerns of enterprise software are declarable. Declare them
> once, derive them everywhere, and what is left over is the actual business.

Enterprise software is not hard because any one feature is hard. It is hard
because ownership, hierarchical access control, audit, versioning, multitenancy,
lifecycle and integration surfaces cross-cut *every* entity. Written per feature,
they decay. Declared once, they cannot.

## Every enterprise application answers the same questions

Not the same features — the same *questions*. Who owns this record; who may see it; what happened to
it and can you prove it; whose tenant is it; where did the data come from; how does the contract change
without breaking the callers you cannot see. Most systems answer them one feature at a time, and find
out in month nine which answers disagree.

This is the ledger. ✅ means built, covered by a named test, and running in a deployment we operate;
🟡 means it works with a limitation stated in the answer; 🔵 means a decision is written down and no
code exists; ⚪ means a gap with no decision taken.

<!-- roadmap:scoreboard:start -->
**24 of 59** enterprise questions have a shipped answer.

✅ Shipped 24 · 🟡 Partial 34 · 🔵 Planned 0 · ⚪ Open 1
<!-- roadmap:scoreboard:end -->

<!-- roadmap:sections:start -->
| Section | Shipped | Partial | Planned | Open |
|---|---|---|---|---|
| Who are you, and what may you do? | 6 | 4 | 0 | 0 |
| What happened, and can you prove it? | 6 | 7 | 0 | 0 |
| Whose data is it? | 2 | 4 | 0 | 0 |
| Where does data come from, and where does it go? | 5 | 4 | 0 | 0 |
| How does it change, and keep running? | 4 | 8 | 0 | 0 |
| Can you prove it, continuously? | 1 | 7 | 0 | 1 |
<!-- roadmap:sections:end -->

<details>
<summary><strong>The full ledger — click to expand</strong></summary>

<!-- roadmap:questions-summary:start -->
| # | Question | Our answer | Status |
|---|---|---|---|
| 1 | How do people prove who they are? | Password sign-in through `ash_authentication`, with remember-me, email confirmation and password reset; sign-in through the deployment's OpenID Connect identity provider when the build configures one (q29, ADR 0071); and API keys for the API and MCP pipelines. Sign-in issues a token that is stored server-side and expires after 8 hours (set explicitly, not the library's 14 days), the session cookie expires with it, and changing a password logs the user out everywhere. Five failed password sign-ins for one address lock it for 15 minutes, counted atomically in Postgres whether or not the address exists. The API and MCP pipelines read either an ordinary user token or a hashed API key from the bearer header; a person issues a key only for themselves, whatever role they hold, and it must carry an expiry (90 days at most), can be revoked, and stops working when its owner is deactivated. The unused magic-link route and its confirmation hook are removed. Not built: SAML and WebAuthn. Password and OIDC sign-in both run on a deployment we operate, where an administrator signs in through its identity provider. | ✅ Shipped |
| 2 | How is "may this actor do this?" decided? | `(role, privilege, depth)` rows evaluated as a pure union of grants — authorization is data, not code. No deny rules, so order cannot matter. | ✅ Shipped |
| 29 | How do enterprise customers bring their own identity provider? | One identity provider per deployment, over OpenID Connect (ADR 0071). The user resource declares an `oidc` strategy when the build sets `OIDC_BASE_URL`; the issuer, client and secret are read at runtime, and a build without them shows no provider button. A first sign-in links the provider's subject only to an existing user who is active, has confirmed the address here, and whose email the provider marks verified. An unknown address, an unverified email, an unconfirmed or deactivated user, a subject already linked to someone else and a second subject for one user are all refused, and no user is ever created. Each attempt is recorded at the `oidc` sign-in door without the email, including one the protocol refuses before any account is looked up (a forged state, a wrong nonce or bad ID token, a replayed code or one that fails PKCE, a provider error or an unreachable provider), by a closed reason; a refusal of a known user is also an occurrence a recipe can react to. The provider's access and refresh tokens are not kept. Every call to the provider verifies its certificate: against the default trust store, or against `OIDC_CA_FILE` for a provider whose certificate is signed by a private certificate authority, and a set but unusable file refuses the sign-in rather than skipping verification. The provider then owns the second factor, password policy and when a person leaves. Not built: SAML, a provider per organisation, and SCIM provisioning. Configured on a deployment we operate, where an administrator's first sign-in linked to an existing account and was recorded as an admission at the `oidc` door. It stays partial because enterprise customers sharing a deployment cannot each bring their own provider yet. | 🟡 Partial |
| 3 | Who owns a record? | Polymorphic user-or-team ownership inherited from the base resource. The Dataverse ownership type per entity is scraped from the corpus, never guessed. | ✅ Shipped |
| 30 | How do accounts appear and disappear when someone joins or leaves? | Joining and leaving are in-app actions today, and a directory does not drive them. Joining: registration creates a user with a confirmation email, and the seeder provisions confirmed users. Leaving: the platform lifecycle's `deactivate` action turns a user inactive. A deactivated user with the right password cannot sign in, a bearer token issued earlier stops authenticating and is revoked (reactivating does not revive it), a session subject no longer resolves, a password reset finds nobody inactive, an API key follows its owner, and the user is no longer a member of the tenant, so it loses its actions and its rows. Role grants can carry `valid_until` and are gone at that instant. The deactivation is recorded in each organization the person belongs to, and the `offboarding` pack (`priv/packs/offboarding/`, installed as drafts) matches it: once a person publishes it with `publish_granted`, its steps run as the recipe runner acting for them, revoke any session still live, archive the leaver's API keys so a reactivation does not revive them, record what the leaver holds there (owned records, open tasks, running processes, recipes, role assignments), and open a review for another administrator. A person reactivated before the run is not touched, and under a revoked or lapsed grant the run records `no_authority` and changes nothing (`test/ash_enterprise/accounts/offboarding_test.exs`). Role assignments are not ended by the recipe, because ending one changes authority and no automation principal does that: while the account is inactive they cannot act, and the review lists them for a person to end. What is missing: no directory is wired in, since there is no SCIM endpoint and `ash_scim` is not a dependency, so departure still depends on someone here being told. | 🟡 Partial |
| 31 | What second factor is required, and how are sessions bounded? | Sessions are bounded at the token, the cookie and the socket; the second factor is the identity provider's. The session token lives 8 hours, set explicitly (`Accounts.TokenPolicy`, host-configurable, a malformed setting raises rather than defaulting), is stored server-side so it can be revoked, and is revoked on deactivation and on a password change. The browser session cookie's max age is the same lifetime, and a LiveView connected before the token expired stops at its expiry rather than acting on. Before each event and each navigation within the page an open LiveView also checks, as a new request would, that its token is still stored and unrevoked and its user can still sign in, so deactivation, a password change or signing out (which revokes the stored token) stops it at its next event or navigation; a message pushed to an idle page is not checked. Five failed password sign-ins lock an identity for 15 minutes. No in-app strategy requires a second factor: with sign-in through the deployment's OIDC provider (q29) the second factor and step-up are the provider's, and this application does not require the provider to assert one. | 🟡 Partial |
| 32 | Who may act as someone else, and is that recorded differently from acting as yourself? | Acting as someone else is gated, recorded and expiring. The record's `created_on_behalf_by_id` names the operator while `created_by_id` names the customer, and every audit event carries `impersonator_id`. A break-glass session names the operator, the person acted as, a written reason of at least 10 characters, a named approver and an expiry (240 minutes at most, host-configurable). Opening one is a request; it is live only after the named approver approves it, a separate audited act by an active person who is neither the operator nor the subject. Opening and approving need a grant and a human actor, never a system actor or an impersonating one. The session ends at its expiry instant, when ended, or when the operator or subject is deactivated. Not built: telling the account owner when a session opens. | ✅ Shipped |
| 4 | How does where you sit in the org chart change what you can see? | A business-unit tree with a materialized path, plus an optional manager/position hierarchy. Grant depth expands to a subtree once per request, never inside a policy check. | ✅ Shipped |
| 5 | Can one record be shared with someone the rules would not otherwise reach? | An `AccessGrant` row — Dataverse's `PrincipalObjectAccess` — adds rights to one record without widening any role. | ✅ Shipped |
| 6 | Are some columns more sensitive than the rows that contain them? | Yes, for reads, on the base resource and keyed by grants (ADR 0073). A resource lists `secured_fields`; reading one takes a role granting the column's own `:read` privilege (`prvReadCredential.number`), written into the catalogue at every boot, at a depth that reaches the row. A row grant does not include it, the Administrator holds every column, and there is no deny rule. Without the grant the value reads as hidden and a filter or search on it matches nothing; a sort on it, and a filter on a calculation or aggregate that reads it, are refused for a reader who does not see it on every row, and keyset cursors are signed, so a cursor a client wrote is refused. A form that sends back what stood in for a hidden value leaves the stored value as it is, and a secured column must be `sensitive?`, so the audit log does not keep its value. A finding that copies it (what the licence reader found on the credential's own detail and tour) is masked the same way, and a test fails any expression calculation or aggregate in the application that reads a secured column. The first secured column is a credential's licence number. `LinkedAccount` keeps its hand-written policy on `connection_id` beside it. Partial: a write to a secured column still follows the row's grant, and a copy kept in another record (the licence document's text, the reader's judgment rows, the run that read it) is read through that record's own grants. | 🟡 Partial |
| 10 | Can a deletion be undone? | A destroy archives the row instead of deleting it: `ash_archival` soft delete, inherited from the base resource, with an explicit `archival?: false` that a reviewer can grep for. A team can now be restored: `Team.restore` clears `archived_at` on a team archived within the restore window (30 days by default, `AshEnterprise.Platform.Validations.WithinRestoreWindow`), found through the `:archived` read. It is human-only and counted as changing authority, so no system actor, engine or automation principal reaches it; it needs write on teams; and the restore is audited with the person who did it. The refusals are tested: no write grant, a system actor, another tenant, outside the window, and a team never deleted. Partial because it is one resource: the other soft-deletable resources have no restore action, so undoing their deletion is still an operator's database operation. | 🟡 Partial |
| 11 | Can you rebuild state by replaying the log? | The `AshEvents` replay machinery is wired, and the clear step is now a configured list (`AshEnterprise.Audit.ClearRecordsForReplay`): it clears only the resources it names, and only where `allow?` is true, which dev and test set and production does not, so production still refuses. It also refuses before deleting anything when the log holds events of an audited resource the list does not name (replay re-runs every event), when events have moved to the archive (replay reads only the hot log), or when the list names the audit log or an unaudited resource. A test replays a log of business units created, nested and renamed, and gets back the same rows, and the replay records no new events. Partial because only that resource is proven: a full rebuild of every resource has not been run, and once retention has archived events the hot log alone cannot rebuild state. | 🟡 Partial |
| 33 | Can the audit log be altered after the fact? | Shipped. Two mechanisms with different jobs: a trigger refuses `UPDATE` and `DELETE` outright, and every event carries a SHA-256 chained to the previous one, so an operator privileged enough to drop the trigger still cannot make an edit look untouched. `mix ash_enterprise.audit.verify` walks the chains; the suite proves it by tampering. | ✅ Shipped |
| 34 | Can a customer see their own audit trail, and only theirs? | Shipped. The log is attribute-multitenant on an `organization_id` the chain trigger derives from stamped metadata, so a tenant-scoped read is filtered by the data layer rather than by a policy written specially for the audit log. Depth answers how much of a tenant you see; tenancy answers which tenant. | ✅ Shipped |
| 35 | Can an auditor be handed a window of evidence without engineering help? | Shipped. `mix ash_enterprise.audit.export --from --to [--tenant]` writes CSV in chain order, including `sequence`, `previous_hash` and `hash` so the recipient can re-verify it rather than take it on trust. It reads through the ordinary action layer, so an export is exactly as wide as its requester's authorization. | ✅ Shipped |
| 36 | How long is evidence kept, and where does it live after ninety days? | Ninety days hot, then archived; never purged before four hundred days from when it was recorded (`AshEnterprise.Audit.Retention`, daily). Audit events and superseded evidence artifacts older than ninety days move to `audit_event_archive` and `evidence_artifact_archive`, tables in the same database. Each move copies the rows, compares the copy (count, every column, a SHA-256 digest over the hashes, and each artifact's content against its hash) and deletes the hot rows only when that holds; a failed comparison deletes nothing and is recorded. One tenant's chain that cannot be verified is recorded as a failed run and does not stop the others, and a backlog larger than one run may move, of audit events or of evidence artifacts (which move one batch a run), is reported as a metric and a warning and drains over the following runs. The immutability trigger allows a delete only of a row past ninety days with an identical archived copy, and the archive's triggers refuse every update and any delete under four hundred days, counted for evidence from the later of its stated collection time and when it was recorded, so a back-dated artifact is not purged early. Purging is off unless configured, refused under 400, and the chain still verifies across hot, archived and purged rows. Not partitioned: ADR 0024's partitions were never created, so the archive is tables, not detached partitions. Partial because expiry has not yet run in a deployment we operate, so no verified archive run is recorded outside the tests, and the archive is only as durable as the deployment's backups (q48). | 🟡 Partial |
| 37 | Are role and permission changes attributable to a person? | Shipped. Role assignments are ordinary audited resources, so granting one produces an event naming the grantor, the grantee and the correlation id of the request — and the record itself now carries `created_by_id`, which nothing populated before. | ✅ Shipped |
| 38 | Where are logs reviewed, and what raises an alarm on a declared audited event? | Alarms on declared audited events are raised in a tenant, and each leaves a record that a person reviewed it. The `security_alerts` pack (`priv/packs/security_alerts/`, installed as drafts), once a person publishes it, opens a review for an administrator other than the people involved when a privileged role reaches someone (assigned to a person or a team, such an assignment that had ended brought back into force, a person joining a team that holds one, such a team restored, or a role people hold granted its first privileged privilege), a break-glass session is approved, an API key is issued, a known person's sign-in is refused for the third time in a row, or a SigNoz alert labelled `security` arrives (a GlitchTip alert arrives as an error and never does). A role is privileged by what it grants, never by its name: a privilege on an operator-only resource, one whose verb reaches an action declared `changes_authority`, or one that writes an Accounts or Security resource (`AshEnterprise.Security.Privilege.privileged?/3`, `priv/packs/security_alerts/README.md`); a custom role that can assign roles is reviewed, a renamed operator role still is, and a role named Administrator that grants nothing is not (`test/ash_enterprise/security/privileged_roles_test.exs`). The reviewer's answer is the record that someone looked, and the event next to each alarm (a role that grants nothing privileged, a privilege that makes no held role newly privileged, an unapproved session, a revoked key, two refusals, another alert category) opens nothing (`test/ash_enterprise/bpmn/alert_review_test.exs`). Inbound alerts come through a signed webhook (`POST /webhooks/alerts-signoz`, `/webhooks/alerts-glitchtip`): each key maps to one organization, and a replay or an unsigned, wrongly signed, stale or other-tenant call records nothing (`test/ash_enterprise_web/alert_webhook_test.exs`). SigNoz is the deployment's log review and alerting (ADR 0065), and it reads the audit chain itself: every committed audit event reaches it as an OTLP log record, shipped every minute from a per-chain cursor that moves only when the endpoint acknowledges a batch (`AshEnterprise.Audit.ExportWorker`, ADR 0025 accepted for this internal half). A record carries only structural fields (resource, action, the actor's id, the tenant, the event's sequence and chain hashes, the correlation id), never the record id or a value of what was written; a rolled-back write or a replay exports nothing, one tenant's batch holds only its own events, and an endpoint that refuses neither fails the write nor moves the cursor, and is recorded (`test/ash_enterprise/audit/otlp_export_test.exs`). Delivery is at least once, deduplicable by tenant, sequence and hash. The rules in `devenv/observability/security/alerts/` filter those records across tenants, including refused sign-ins for addresses with no account, which sit in the chain with no tenant and are exported best effort after a settle window; three metric rules watch the export's lag and retention's backlog and failures, and every attribute and metric a rule names is one the application sends (`test/ash_enterprise/observability/security_rules_test.exs`). SigNoz is an observability platform, not a full SIEM: no detection-rule library, threat intelligence or cross-source correlation, and it keeps log records for days; the chain in the database stays the record. Nothing is exported until a deployment sets its OTLP endpoint, the rules notify nobody until a channel is set up, and neither tool signs a webhook, so their alerts reach the webhook only through a signing relay the owner supplies. Shipping to a customer's own SIEM is ADR 0025's other half, still proposed. What is only logged: every other audited write (role revocations, other privilege changes, posture changes, data changes, exports), refused sign-ins below the third, and every read, since reads are not audited. There is no review rota beyond these tasks, and the review proves that someone answered, not that the answer was right. | 🟡 Partial |
| 56 | Can a document issued here be stood behind years later, and who decides what it asks and says? | Partly built. A tenant issues a document from its own rows: the document's kind reads them server-side as the issuing person, through their policies, so a caller passes which record and never what it says, and a document cannot state what its issuer could not read. The worked example is a credential status letter from the synthetic clinic to a clinician. A document is a pure function of recorded inputs (ADR 0067): its payload and typed facts are frozen at issue, the issued bytes are the record, and a snapshot pins every definition, the engine and the fonts by hash, so a re-render of a stored run within that pinned environment is digest-equal. What the document said is sealed under the erasure scope of the person it is about (the letter's clinician), named by the kind, or the requester's own when the kind names none; a shred makes it unreadable and destroys the issued bytes unless a run in a surviving scope shares them, and the stored snapshot names nobody. Schema, layout, theme and wording are separate axes (ADR 0068); the clause, draft, interview (ADR 0076) and impact (ADR 0077) machinery ships with it and is exercised on synthetic kinds, while the worked example carries no clause, question or fee line yet. | 🟡 Partial |
| 59 | Can what a model said be reproduced, and can it be taken back? | A judgment is recorded when it is made and read back afterwards; it is never recomputed, because a second call would answer differently (ADR 0040). The ledger row names the question version and the model's own probabilities, and the state the model saw is kept sealed. Whether erasing a subject should also erase that state is still pending with ADR 0024. A person's verdict on a judgment is its own record and feeds the calibration sample. Partial: the ledger, the sealed state and human verdicts are built; the erasure decision is open; replaying an old judgment against a newer table is built for facts and not for every consumer. | 🟡 Partial |
| 7 | Is every change recorded, including who and from where? | `AshEvents` writes a central append-only log on every create, update and destroy of a resource on the platform base, by default — inherited from the base resource, not wired per resource, so a new table cannot quietly have no history. A resource opts out only with `audit?: false` in its own file; among those that do are the append-only logs (model calls, agent run journals, the business-event ledger), read-only lookups and sync cursors. Who is recorded: the event names the acting user, and its metadata names a system actor, an automation principal and the person it acted for, or an impersonator, under a correlation id shared by every write of one request. Not recorded: where the change came from. No network address, user agent or client is captured, so a change can be tied to the request that made it but not to the place it was made from. | 🟡 Partial |
| 8 | Can you follow one request across the whole system at 3am? | One correlation id per request, stamped into audit metadata and OTel spans, and carried across process boundaries explicitly. | ✅ Shipped |
| 9 | Are illegal state transitions impossible, or merely discouraged? | `ash_state_machine` generates one named action per legal transition from the canonical Dataverse lifecycle. There is no generic `:update` that can set a state. | ✅ Shipped |
| 12 | How are tenants separated? | Attribute multitenancy on `organization_id`, inherited by every resource — never schema-per-tenant, and never per-department. | ✅ Shipped |
| 13 | Does tenant isolation hold even when authorization is wrong? | Yes, and it is asserted as a separate property: the conformance suite checks isolation independently of every grant path. | ✅ Shipped |
| 14 | Can you erase a person on request? | Partly, by crypto-shredding (ADR 0024's erasure half). Content that arrives through an external connection -- raw landings, canonical messages, conversations and calendar events, and the copies of that content in the audit log -- is sealed under that connection's erasure-scope key, and `shred_scope` destroys the key: rows, structural columns and the audit hash chain survive, the content reads as an explicit `shredded` marker. A correspondent (`Canonical.Person`) can now be erased by their address, with a receipt: `PersonErasure.erase` (and `mix ash_enterprise.erasure.erase_person`, a dry run by default) shreds the person's own `data_subject` scope and those of every record merged into them, blanks their name and blind index, deletes their MDM attribute statements, staged rows and derived joins, and shreds a sign-in account's own request and assistant-thread scopes, in one transaction that only an operator, never a system actor or automation, may run (`test/ash_enterprise/erasure/erase_person_test.exs`). What is still missing: backups and WAL keep the wrapped keys until they age out; the MDM source landings (`mdm_source_records`) are not reached; audit events written before the seal (merge provenance) and the audit event of every MDM staging keep plaintext; the sign-in account's own row and core platform resources (users, organizations) are not erased; there is no request intake or 30-day clock. On a deployment we operate, a seeded test person was erased on 2026-12-05: one person, one key scope shredded and two attribute statements deleted, after which the address finds nothing. | 🟡 Partial |
| 15 | Where does the data physically live? | Partly. ADR 0042 declares zones: a jurisdiction, a classification ceiling and the residency restrictions a zone cannot satisfy. Data is admitted into a store only if its own tags are admissible there, and every unknown case (no zone, an untagged row, a malformed tag, a zone past its review date) is refused. The admission rule is built and used on the Gmail and Slack projection path. Nothing is declared by default, so a deployment that declares no zone fails closed; the rule is added per ingest action rather than inherited by every resource; and tenancy is still attribute-based in one database, so physical placement of the database itself is the deployment's. The model is one deployment per jurisdiction: a deployment declares the zone its database is in and maps each store and egress destination it is configured with to a declared zone, and `mix ash_enterprise.residency --check` fails on an unmapped store, an egress host outside every zone, an undeclared zone or a zone past its review date (docs/runbooks/residency.md). The check reads configuration, so a hard-coded endpoint is not seen by it. On a deployment we operate, the stores are mapped and the check has passed since 2026-12-07: the database and its job queue sit in the declared zone, the in-zone model host is in the zone, and hosted models are blocked. | 🟡 Partial |
| 39 | What crosses the tenant boundary, and to whom? | A design-time register of egress paths, generated into `docs/data-inventory.json` beside the inventory: one row per way data leaves the database (the provider proxy, guarded and judgment model calls, the assistant runtime, lineage events, account mail, trace export, the golden-record and audit exports, and every operation declared through `AshOperations`, read from its DSL). Each row names the class of recipient, the classes of data it can carry, and the gate that governs it, or says `none` with the gap in prose: the provider proxy and account mail have no tenant-level gate, and the guarded model path consults the deployment-wide in-zone flag but not the tenant's recorded opt-in. A test scans `lib/` for egress shapes and fails on a module that holds one and is in no row; it is a text scan with a known list of shapes, so a client library outside the list passes unseen. Not built: a list of a deployment's live sub-processors (the register names classes of recipient; the deployment owner records the actual vendors), a tenant-facing report, and an attestation of what a running deployment sent. | 🟡 Partial |
| 40 | What does an AI model see, and can a customer opt out? | Partial. What a model sees is what the person it acts for may read: an agent is an actor with that person's permissions (thesis 5), and a column secured with `secured_fields` reaches it only through that person's grant on the column (ADR 0073). Where it may be sent is ADR 0026 as amended and ADR 0042: a model inside the data's own zone is not a disclosure, and a model outside it is a sub-processor, called only for a tenant that has recorded `sub_processor_opt_in` on its organization, which is data and audited like any update. That opt-in is enforced at the one guard every model call passes (`AshEnterprise.AI.Models`), on every path: the helper console, proposals, extraction, agent runs and the assistant. No tenant, an unknown tenant, another tenant's opt-in, or `REQUIRE_IN_ZONE_MODELS` is a refusal before anything is sent; only a declared tenantless caller sending no tenant data (the catalogue translator) reaches a hosted model without one. The assistant runs on the in-zone profile only, so an opted-in tenant still gets no hosted fallback there. The record is metadata only: each call, refusals included, is an `AshEnterprise.AI.ModelCall` row with its tenant, model, residency and usage, never a prompt, an output or an error message, and a tenant reads its own outside-zone calls through the `:disclosures` read. An agent run's journal keeps the turns, sealed under the subject's erasure key (ADR 0056). Partial: a customer cannot opt out of in-zone inference, and there is no tenant-facing report screen beyond the `:disclosures` read. | 🟡 Partial |
| 16 | How does data get in from systems you do not own? | An Oban job runs a Meltano/Singer tap and lands raw rows in an operator-only landing resource sealed for erasure; host-declared projections promote them into ordinary platform resources, so ingested data acquires ownership, tenancy and audit at promotion. Provider APIs (Gmail, Calendar, Slack) land into the same resource through Nango. The schema-to-resource generator is not built. | 🟡 Partial |
| 17 | How do you integrate N SaaS systems without writing N×M integrations? | One contract per category rather than one per (your app × their API). Nango holds the provider edge — OAuth, token refresh, the proxy — and the sync logic stays here as Ash actions over Oban, so a policy gates which actor may trigger a sync and the ordinary audit log records it. Nango's free self-hosted edition gates syncs and webhooks, which is why the design is split that way rather than generated wholesale. Built for Google Calendar, Gmail and Slack (2026-10-12); webhooks are not. | 🟡 Partial |
| 18 | Can you trace a value back to the system it came from? | At the job and dataset level, yes. `ash_open_lineage` emits OpenLineage events from every platform write and every sync, and `AshEnterprise.Lineage` stores them as jobs, runs and job runs, drawn as a graph at `/app/lineage`. A run's id is the correlation id the audit log already carries, so the audit entries of a run and the run of an audit entry are each a lookup. Events carry names only, never an actor, a tenant or a value. Not built: tracing one value back to its source system. Neither Meltano nor Airbyte emits OpenLineage, so the graph has a hole exactly where external data enters, and that is stated rather than drawn over. Lineage rows are kept for 14 days. | 🟡 Partial |
| 19 | What data do you have, and who owns it? | A generated, read-only inventory of declared schema and ownership kind: `mix ash_enterprise.data_inventory` writes `docs/data-inventory.json` from the declarations every resource was compiled with, and CI fails when the file is stale. Each entry carries the domain, table, ownership kind, tenant-scoped or global, audit and archival switches, CDM provenance, API exposure, which attributes are `sensitive?` or sealed, and which are secured columns, with the privilege each is read through. Classification is derived, never declared: a narrow name heuristic flags attributes that look personal (contact details, a person's names and login, an identity provider's subject), and one that is neither sensitive, sealed nor listed with a reason fails the check. It is a projection of the code, not a second source of truth, and it makes no claim of compatibility with any catalogue's schema. Not built: named data stewards (ownership here is a resource-level kind, which says who may be granted access, not who is accountable; accountable people are a deployment owner's input), a push to an external catalogue, and any attestation of what a running deployment holds. | 🟡 Partial |
| 20 | How do people get reports out of it? | As CSV, under the same policies as every other read; built and running on a deployment we operate, where teams, business units and positions came out of `GET /api/exports/:type` as CSV in about a second each and a request with no key was refused. The business units, teams, users and audit trail surfaces each offer an Export CSV button that re-reads the table as the signed-in person, with the current search and filters, so the file holds exactly the rows their grants reach and only the columns the surface declares (up to 10,000 rows). A whole exposed collection comes out of `GET /api/exports/:type` with an API key, streamed (see q42). Dashboards and ad-hoc analysis are not provided: Superset over views filtered by the same actor context (ADR 0014) is still the plan for those, and Metabase loses because its row-level security is paywalled. | ✅ Shipped |
| 21 | The same customer arrived from three systems — which one is real? | In-Ash resolution is built. Source records land with temporal history; deterministic and fuzzy matching are banded by a DMN table; a steward queue takes person-gated verdicts; and a merge picks a winner per attribute under the tenant's survivorship policy, which can rank sources (`source_rank`), records the provenance of each choice with the source and statement it came from, repoints the source identities and can be unmerged, all under one correlation id. The golden record is an ordinary platform resource, so it inherits ownership, tenancy, audit and policy. | ✅ Shipped |
| 41 | How do other systems find out that something happened here? | Built and running on a deployment we operate (ADR 0075), where an endpoint registered for team creation received a new team as one signed CloudEvent on the first attempt, and the receiver verified the signature with the endpoint's secret. A person registers an outbound webhook endpoint for their organization: a public HTTPS URL on port 443 and the event types it wants, chosen from a catalogue derived from the code (the create, update and destroy of every audited resource with a public API type). Every minute the organization's own audit log is read from the endpoint's cursor, which starts where the log stood at registration, so history is never replayed. Each matching event is sent once as a CloudEvents 1.0 nudge naming the record and carrying nothing else of it; the receiver reads the record through the API with its own key, so it learns only what its grants allow. Each send is a declared operation (`ash_operations`) behind a disclosure gate, signed per Standard Webhooks v1 with the endpoint's own secret (shown once, sealed under its own erasure scope), and sent only to an address the egress guard vetted as public, without following redirects. Delivery is at least once with a stable `webhook-id`: retried after 1 minute, 5 minutes, 30 minutes, 2 hours and 12 hours, then dead-lettered, and three dead letters in a row disable the endpoint until a person re-enables it. The thin payload and the catalogue's scope are the design, not a gap. Not built: registering and rotating from the web surface (code interface only), and per-tenant rate limits. | ✅ Shipped |
| 42 | How does a customer get fifty thousand rows in, or out? | Out: built and running on a deployment we operate. `GET /api/exports/:type` streams one exposed collection (business units, teams, positions) as CSV to a person holding the export privilege (the seeded Administrator role, and anyone a tenant grants it), with a bearer API key. The rows are read as that person, in their tenant, through the resource's own policies, in keyset pages of 250 sent as they are read, so the set is never held in memory; a column a field policy withholds is written empty. The `scale` CI job exports 50,000 teams this way on every run: 5.7 s for 10.7 MB in 201 reads, the reading process never above 1.5 MB (the fixture on a CI runner, not a deployment). Exports are recorded as telemetry (type, row count, duration), not as rows. The audit log has its own export with its chain columns. In: built and running on a deployment we operate, where a 50,000-row file landed in 1,034 s (48 rows a second) and was staged in 1,946 s with no row refused, about three times slower than the CI runner below and just over its ceilings. The MDM staged import (`/app/mdm/import`) is the one bulk path in; there is no generic import into any table, because it would skip the mapping, the stewardship and the person gate. A file of up to 50,000 rows and 30 MB (both configurable) is kept on the server, never as rows in the wizard. The batch opens as the person, so a person who may not open one lands nothing. The batch worker lands the file 1,000 rows at a time as raw source records in the batch's tenant, then stages and matches, in one-minute slices with the job snoozed between them so Oban's Lifeline never starts a second copy. A row that cannot land (malformed, or a residency the landing region does not admit) is recorded with its spreadsheet row number and why, listed on the batch and exportable as CSV, and the rest land; the same file again lands no new record. The durability CI job imports 50,000 rows with a commit per row: 342 s to land (146 rows a second) and 616 s until the batch is staged, with ceilings at three times those (docs/runbooks/bulk-import.md; a fixture on a CI runner, not a deployment). JSON:API and GraphQL paginate and neither is a bulk path. | ✅ Shipped |
| 55 | How does production data reach an environment where the rules that protect it do not run? | A dump pipeline, not the action layer: greenmask (v0.2.23, pinned by sha256 in CI) transforms a pg_dump in flight, with a config generated from the resource declarations by `ash_greenmask` (ADR 0032). The platform base carries the extension and 39 resources declare how their columns may leave production: an address becomes a hashed address at example.com, names, provider ids and credential numbers a salted hash, every password hash one bcrypt hash of a discarded secret, the erasure keys' wrapped keys a byte that unwraps nothing, so no sealed value opens in a copy, and the MDM raw landings, staged rows and mapping proposals an empty object, since a landed row's keys are a spreadsheet's own headers. Generation is strict: a stored resource with a `sensitive?` attribute and no position fails `mix ash_greenmask.gen.config --check` in CI, and a test holds every personal-looking column in the data inventory to the same rule. A name says nothing about what a JSON column holds, so a test lists the 92 JSON columns still copied as they are, awaiting a decision each, and fails on a new one with no position. The hash-chained ledgers, the compliance event log and the credential tables are copied empty, and large objects are not copied. A CI drill (`scripts/greenmask-drill`) gives each transformed table the seeded database left empty one synthetic row, plants a sentinel in every transformed column, validates the config against the schema, copies and restores through greenmask, and fails if a sentinel survives anywhere but its control or a transformed column had no row to plant in. What it makes is pseudonymised, not anonymised: ids and timestamps are copied, and the salt is key material the operator keeps (docs/runbooks/production-copy.md). On a deployment we operate, the known-value drill (`scripts/greenmask-drill --known-values`) copied the live database through greenmask, with a salt kept as a host-only secret, and found none of the values it sampled from the 20 transformed columns that held any in the same column of the copy, and every excluded table empty; the copy was then dropped (docs/runbooks/production-copy.md, drill log). Not built: scoping a copy to one tenant. | ✅ Shipped |
| 22 | How do you move onto this platform from a database you cannot stop? | `ash_strangler` maps a well-modelled resource onto the legacy schema through a closed grammar of typed combinators whose reverses are built rather than guessed, and moves it through four cutover phases without hand-written SQL. **Running here**: `legacy.users` is read through a compatibility view as an ordinary platform resource, a durable change ledger drained by an Oban worker (with a five-minute sweep as the recovery net) keeps that surface live, the same change is *projected* into a table this application owns, and a nightly reconcile compares the view with that table by checksum over key ranges, repairs what disagrees and reports counts and key ranges (`docs/runbooks/legacy-migration.md`). That is moving onto the platform while the source keeps running: read, project, reconcile. Still partial, and deliberately: this is not a cutover, and it is one entity on the same database instance. The legacy database remains the system of record, and the mapping is not invertible in documented places (`full_name` cannot be split back into first and last, five legacy states collapse onto two lifecycle statuses, `company_id` is unmapped), which is exactly what a true cutover would have to resolve. | 🟡 Partial |
| 23 | How do the processes people actually follow get modelled? | `ash_bpmn` compiles a BPMN document into an immutable versioned graph and executes it with a token interpreter over Postgres and Oban, with an embedded designer. Gateway conditions are FEEL, the DMN expression language -- the hand-written expression evaluator it replaced is deleted. **Running here**: the six resources sit on the platform base resource, so a process instance is an ordinary owned, tenant-scoped record and the engine's bypass is the first policy in the base's own set. A published baseline, four seeded requests covering every branch of the gateway, and two tenants on different versions of the same key. | ✅ Shipped |
| 24 | How does an action get a second person's approval before it takes effect? | A change dropped on any action: work item, materialized candidate list, maker-checker exclusion applied by subtraction at candidate resolution rather than as a `forbid_if`, delegation, and escalation timers that get cancelled. **A work item is a platform resource here** -- owned, tenant-scoped and audited -- so who may approve is the same union of grants as who may read, and both the manager and executive approval branches are reachable in the demo. The refusals are now asserted, not only the positive case: a member who is not a candidate, a member whose role reads every task, a candidate for another task and another tenant's candidate are each refused and the task stays open. | ✅ Shipped |
| 25 | How do API contracts change without breaking the callers you cannot see? | Partly: a change is detected and announced, not yet presented as several versions at once. The public API (the JSON:API routes and the GraphQL schema, both generated from the Accounts domain) is pinned under `priv/api/` as a canonical OpenAPI document and an SDL file with a sha-256 lock, and `mix ash_enterprise.api.contract --check` fails CI on any drift between that pin and what the resources generate. A breaking change (a removed route, property, field or argument, a changed type, an input newly required of a caller) fails CI unless main already announced it: CI compares the pin a change commits with the pin at its merge base with main, and passes a breaking change only when main's own `priv/api/deprecations.json` named the element at least 90 days before a sunset that has now passed, counting from the day the entry reached main rather than the date it claims, so an announcement added or back-dated in the same change permits nothing (`test/ash_enterprise_web/api_contract_test.exs`); an additive change re-pins freely. While an announcement is live, a request for a deprecated route or the GraphQL endpoint is answered with `Deprecation` (RFC 9745), `Sunset` (RFC 8594) and a `Link` to the notice (docs/runbooks/changing-the-api.md). Not provided: a caller cannot pin a version and be served that version's shape (`ash_api_versioning`, ADR 0019, is still proposed), GraphQL field-level deprecation is announced in the notice rather than on the response, and nothing yet proposes a sunset from real traffic. | 🟡 Partial |
| 26 | How do you ship a change to some users first? | Through tenant feature flags (ADR 0072). A build declares its flags; each tenant decides who sees one with an audited, tenant-scoped row: off, on for everyone in the tenant, or targeted at named people, the members of named teams, the subtree of named business units, and a percentage of people by a bucket that is stable per person and key. The rows are resolved once per request (and before every LiveView event) into the person's `ActorContext`, so checking a flag is a set lookup that never queries, and a change reaches a person at their next request or event. An undeclared key is off; `FLAGS_OFF` kills a key in every tenant without touching a row. Flipping a flag is a person's act, needs a grant, and is in the audit log. Policies are not a substitute and never read a flag: they answer *may you*, not *is this on*, and conflating them produces a `beta_user` role you then have to revoke from everyone. Not provided: environments, percentage-of-time, scheduled flips and a management screen (flags are managed through the code interface and `mix ash_enterprise.flags`). On a deployment we operate, two flags are on for a whole tenant and one is targeted at a single named person, on for them and off for the tenant's other members; each setting and each targeting is in the audit log. | ✅ Shipped |
| 27 | How does the schema itself evolve without drifting from the model? | Migrations are derived as a diff against committed resource snapshots, and the diff is a CI gate — so a resource change without a migration fails the build rather than surfacing at deploy time. | ✅ Shipped |
| 28 | Can you tell what is happening in production? | Instrumentation is the `ash_enterprise_telemetry` package (`telemetry/`, on main): `AshEnterprise.Telemetry.setup/1` registers the Ash tracer, so every action, query and calculation becomes a span with no per-resource wiring, plus Phoenix, Ecto, Oban, outbound HTTP and GenAI spans, with correlation ids carried across them. The OTLP exporter is switched on by `OTEL_EXPORTER_OTLP_ENDPOINT` in `config/runtime.exs`; with it unset nothing is exported, and a bounded in-memory trace ring serves the dev loop. ADR 0065 chose the receiving end, SigNoz for traces, logs and metrics and GlitchTip for errors, superseding ADR 0018, and `devenv/observability` runs both beside the application in development. Not here: this host does not enable error reporting to GlitchTip, and no deployment we operate runs the backends, collects the signals or alerts on them. | 🟡 Partial |
| 43 | Can a deploy happen without downtime, and can a migration be reversed? | Partial. Every generated migration has a `down`, and `ash_strangler`'s four-phase cutover is built precisely so a legacy migration can be reversed at any phase. The reversible half is now checked, not assumed: every migration newer than a recorded floor (`priv/repo/REVERSIBLE_SINCE`) rolls back through the release's `AshEnterprise.Release.rollback/3` and replays to the same schema in CI (`scripts/migration-round-trip.sh`, which first proves it can fail on fixture migrations), a pinned Squawk reads the SQL of those migrations and blocks dropping or renaming a column or table, changing a column type and adding a required column unless a contract step is acknowledged with a reason (`scripts/migration-lint.sh`), and the backup drill can roll the newest migration back and forward on a restored copy and compare row counts (`--rollback-to`; `docs/runbooks/deploy-and-rollback.md`); on a restored copy of a deployment we operate, the newest migration rolled back and replayed with no table's row count changed. Older migrations sit below the floor: their generated `down` bodies were never run and are not claimed. What is still untested is the app's own rolling deploy: nothing proves an old and a new node can serve the same schema at once, which is the property zero-downtime actually needs, and a single node restarted on deploy cannot show it. | 🟡 Partial |
| 44 | Does it still work for a customer with fifty thousand of something? | Built, measured on CI and deployed: the page limits are in the code, so a deployment we operate runs them with no configuration. Every list read on a platform resource names a page size: a transformer gives each read that is not a get or a manual read a `default_limit` of 50 and a `max_page_size` of 250, so a page asked for without a limit gets 50 rows and no request gets more than 250, while an internal read that asks for no page still returns a list. The JSON:API index and the GraphQL list on business units, teams and positions serve a `:list` read whose paging is required, so a request that names no page gets 50 rows and a next link, never the table; a type's to-many relationship fields (child business units, ancestors, child positions) are keyset pages too, so one page of a list cannot carry a whole child table and an asked-for size is clamped to 250; a test walks every index route, list query, GraphQL relationship field and AI read tool and fails on one that could return a table. The `scale` CI job seeds 50,000 audited teams in one tenant: an unpaged JSON:API index, its next page and a GraphQL list each issue the same 12 queries at 1,000 rows and at 50,000 (at 50,000 rows the index and its next page took 83 ms each and the list 59 ms on a CI runner, against ceilings of three times the first CI measurement), and a business-unit-depth role's page is one query, on teams (25 ms). Seeding the 50,000 took 92 s. The numbers are the template's own seeded fixture on CI hardware, not any deployment's. Not measured at that size: writes, exports, the A2UI surfaces, the AI lookups that read a window before keeping their first rows, and every resource other than teams. | 🟡 Partial |
| 45 | Can a customer change how it behaves without a deploy? | Partial, and less partial than it was. A tenant can fork a process or a decision, edit it in the browser and publish it as its own version, with no binding row meaning 'follow the platform baseline' -- so changing behaviour is data, and reverting is deleting a row. Drift from a newer baseline is reported, never merged. What is still a deploy: adding an attribute is a resource change and a migration, and a tenant can try a draft or published decision against sample inputs before publishing it (the Try it panel at `/app/decisions/:key/try`, which records nothing and is covered in `test/ash_enterprise_web/live/decisions/try_live_test.exs`). | 🟡 Partial |
| 53 | How are business rules expressed, versioned and changed without a deploy? | As DMN, in `ash_decisions`. A decision is a DMN document -- the single artifact, with no second copy of the rules in a table to drift from it -- versioned and immutable on publish, edited in dmn-js, and evaluated either by a business rule task inside a process or by trigger routing deciding which process to start. The engine is adopted rather than written and measured at 97.68% of the official DMN TCK. `OUTPUT ORDER` and `RULE ORDER` are refused at compile time because both make document order semantically significant, which is the same order-dependence the authorization model rejects. Publishing runs a verifier over every decision table: overlapping rules under `UNIQUE` or `ANY`, gaps in the input space and rules that can never fire are proved, an error-severity finding blocks the publish, and whatever the verifier cannot decide is recorded as an open obligation rather than reported clean. Every evaluation records which version decided, what it saw and which rules fired. An author can run any readable version against sample inputs before publishing, on the Try it panel at `/app/decisions/:key/try`: typed inputs, the answer, the rules that matched and the hit policy, with invalid input refused and no `Evaluation` written (`test/ash_enterprise_web/live/decisions/try_live_test.exs`; the version resolver is covered in `test/ash_enterprise/process/decision_resolver_test.exs`). What is missing is the panel inside the dmn-js editor itself, a way to try a platform baseline without customising it, and sample inputs saved with the draft. | 🟡 Partial |
| 54 | Can a UI built on the new model be driven by a database the old application still owns? | Yes, and it is demonstrated rather than asserted: `INSERT INTO legacy.users` in `psql` reaches a surface generated from `AshEnterprise.Accounts.ProjectedUser` -- an Ash-owned table with real columns -- without a reload and without anything in that surface knowing a legacy database exists. The chain is an `AFTER` trigger, `pg_notify` on commit, a durable ledger row written in the legacy transaction, a drain worker that upserts through an ordinary Ash action, and `Ash.Notifier.PubSub`. What it costs: the projection is eventually consistent, and `projected_at` is a column so the lag is on screen rather than hidden. A row that fails to project is retried by the drain (ten attempts, a five-minute sweep behind it), and a nightly reconcile compares the legacy view with the projected table, repairs disagreeing key ranges as the drain ingests a row (the same projection entry point and the KYC compliance events, in one transaction) and reports counts and key ranges. It compares the lifecycle the projection derives as well as the copied columns, and reports, without repairing, a projected row still live while its legacy row is archived; a projected row whose legacy row was hard-deleted is reported and never deleted. What is left: drift is telemetry only (no stored run record, no finding), and the scope is one entity on a same-instance schema with no cutover. | 🟡 Partial |
| 46 | Which named controls does any of this actually satisfy? | Partial. `docs/COMPLIANCE.md` maps 7 SOC 2 criteria, 4 ISO 27001 controls and 4 GDPR articles to the questions above and through them to the proof of each, generated from the same ledger so it cannot drift. `docs/controls.json` also carries an ownership row for each of the 61 SOC 2 criteria: a class, an owner role, and the evidence producer, operating process and test wherever one exists. 31 rows have nothing missing; 30 still lack a process, a test or a producer, and CI lists every missing piece (`mix ash_compliance.controls.check --report`) while a test refuses a reference that does not resolve. The 19 operator process templates `ash_compliance` ships each have one row in the `soc2` pack's map (`priv/packs/soc2/`): eight are recipes that open a human-only review (seven on a schedule, one on an inbound alert), four reuse a recipe or process the application already has, and seven carry the reason no audited event can start them; a test refuses a template with no row or two, an empty row or a recipe nothing uses. That closed 30 of the 101 missing pieces (71 remain). The pack installs as drafts and nothing runs until a person publishes it. A row says who owns a criterion, not that it operates; evidence is recorded only where a producer exists (the daily chain verification records CC4.1 and CC7.2), and every other criterion reads as unknown. An auditor can be handed the result: `mix ash_enterprise.audit.export --tenant --as --from --to --out` writes one tenant's audit package for a period, behind its own privilege (`read` on `AshEnterprise.Audit.Package`, global only): the criteria in scope with each one's control-file row, the evidence collected with each criterion's freshness at the period's end, the open findings, the review tasks and their outcomes, and the audit chain's verification, as plain JSON and as OSCAL 1.2.3 assessment results built by `ash_compliance`, whose suite validates them against NIST's published schema. It never reports a criterion as satisfied: unknown evidence is a not-satisfied finding, and the rest are observations. The map covers technical prerequisites only; certification also needs policy, process and an auditor, and the document says so first rather than last. | 🟡 Partial |
| 47 | What is promised about uptime, and what happens when it is missed? | Open: the template now says how uptime is expressed and measured, and the promise is still the owner's. `GET /health` answers without a sign-in and carries no data: 200 when the database and the job runner answer, 503 otherwise, the status, the version and each check (`test/ash_enterprise_web/health_test.exs`). A default objective is written down as SigNoz rules and a dashboard (`devenv/observability/slo/`): 99.5% of `/health` probes answered over 30 days, alerted on a fast and a slow error-budget burn and on no probe answered for 10 minutes, and p95 Ash action latency under 500 ms. Those numbers are unmeasured defaults, since nothing has run against them for 30 days. A missed objective is an alert, and an alert that reaches the application opens an incident (q49). What is the owner's: the prober that calls `/health`, the number actually promised to customers, a status page, and what a missed month costs. The SLI is measured where the application answers, so a node that answers nothing shows only as missing probes. | ⚪ Open |
| 48 | How quickly can you come back from losing the database? | A backup and restore drill exists and CI runs it on every push to main and to `ci/**` branches, and on every pull request: `scripts/backup-restore-drill` dumps the database with `pg_dump -Fc` from one snapshot, restores it into a fresh database, and checks the copy (every table's row count against the snapshot, every audit chain verified on the copy), reporting the dump's size, SHA-256 and how long the dump and restore took; a tampered chain or a missing row fails it. The `backup-restore-drill` CI job runs it against a seeded database on the service Postgres, and `docs/runbooks/backup-and-restore.md` is the procedure. On a deployment we operate it has run on the deployment's own data: a 660 MB dump in 132 s, restored in 46 s, every one of 214 tables matching its row count and 11 audit chains (165,312 events) verifying on the copy. Partial because the drill is a script, not a named test, and nothing here configures where backups are stored, how often they run, point-in-time recovery or replication, so no RPO or RTO is committed to; that one restore is the measurement an owner would start from. | 🟡 Partial |
| 49 | When something breaks at three in the morning, what happens? | Partial: what happens is written down and built up to a task, and the rest is the owner's (`docs/runbooks/incident-response.md`). A SigNoz or GlitchTip alert that reaches the inbound alert webhook (q38) is recorded in the key's organization as an `alert.firing` occurrence and opens an incident there; a duplicate for the same rule joins the open incident instead of opening a second, and a resolved alert closes it. Once a person publishes the `incident_triage` pack (`priv/packs/incident_triage/`, installed as drafts, human tasks only), opening an incident gives the tenant's starter On-call role one triage task on the task list, which a person resolves or escalates to an administrator; a person not on call neither sees nor takes it, another tenant's alert opens nothing, and every step is in the audit chain (`test/ash_enterprise/bpmn/incident_triage_pack_test.exs`, and end to end through the webhook in `test/ash_enterprise_web/incident_webhook_test.exs`). Still missing: neither tool signs a webhook, so a relay that holds the key is the owner's; the task list wakes nobody; and the rota, a pager and what the customer is told are the owner's. | 🟡 Partial |
| 50 | What is in the build, and can you prove nothing else is? | Partial. CI runs `mix hex.audit` for retired packages and `mix sobelow` for web vulnerabilities on every push, `mix.lock` pins everything transitively, and a test fails when a git dependency or an override is missing from `docs/BLEEDING-EDGE.md`. A supply-chain workflow runs on every push and daily: it builds CycloneDX SBOMs for the Elixir and npm trees, a gate fails when a locked production dependency (a git dependency at its locked commit included) is missing from the SBOM or recorded at another version, and `mix hex.audit` and OSV-Scanner check the lockfiles for published advisories, so an advisory published after the last push is seen the next day; an advisory accepted for now is listed in `.github/osv-scanner.toml` with its reason and an expiry date, after which it fails the scan again. The base images are pinned by digest and a weekly job builds the image. The SBOM file is attested on main; nothing is published, so there is no image or release to attest. The apt packages in the image are not pinned, there is no reproducible-build check, first-party git dependencies are pinned by `mix.lock` only and follow their branches through lock bumps, and no dependency update service is configured. So the dependency set is checked, SBOM-listed and scanned daily; it is not attested as a published artefact. | 🟡 Partial |
| 51 | Can you show a control operated continuously for twelve months? | Partial. This is the question the rest of the section is really asking. What exists: an unbroken, verifiable hash chain covering every write, exportable per tenant for any window, and an ownership row for each SOC 2 criterion in `docs/controls.json`. Now scheduled: every chain, hot and archived, is verified daily and the result stored as an evidence artifact for CC4.1 and CC7.2, findings included (`AshEnterprise.Audit.ChainVerifyWorker`), and `ash_compliance`'s freshness sweep runs hourly for every organization, so a daily control whose last result is older than a day becomes an open `:unknown` finding, and is resolved when fresh evidence arrives. Retention keeps the window: ninety days hot, nothing purged before four hundred (q36). The audit package (`mix ash_enterprise.audit.export`, q46) hands an auditor any period of it for one tenant: how many daily verifications were recorded, every artifact with its hash re-checked, each criterion's freshness at the period's end, and the chain verified whole, hot and archived; a chain that does not verify is reported as broken, in the JSON and as an OSCAL finding, never passed over. Still missing: twelve months of it actually running, most criteria having no producer recording evidence at all (they read as unknown), and any evidence that anyone reviewed the log (q38). | 🟡 Partial |
| 57 | When may a model's answer decide something, and who may let it? | A model answers a declared, typed question with a probability, and a published band table (a DMN decision from `ash_decisions`) turns that probability into admit, review or omit. The model never decides: a band table that cannot say which row fired is refused, an answer the table does not admit stays a review or unknown rather than folding into yes or no, and only admitted facts decide what a system acts on. An automated act runs as the automation principal under a grant, intersected with the person who requested it, and a learned change arrives as a proposal that only a person adopts (ADR 0043, ADR 0047). The learner half of ADR 0047 is now built too: `AshMdm.Tuning` learns the match-rule weights and `Mdm.MatchReplay` replays them, with the four-way split discipline (`optimise`/`calibration`/`test`/`audit`) enforced in code since 2026-12-08 (ADR 0096 Gate 0) — a disjoint held-out replay trains on the optimise split only, and publication refuses a colliding optimise hash. Partial: the observe, band and admit path, the principal and its intersection rule, person-confirmed proposals, the statistical learner and Gate 0 are built; no admission gating of general search learners exists yet, and the split discipline's home is still the host, not `ash_judgments` (see docs/UPSTREAM-EXCEPTIONS.md). | 🟡 Partial |
| 58 | How is a model's reliability measured before anyone relies on it? | Each question belongs to a family, and a family is calibrated against labelled samples: a calibration run records the sample size, the error against the stated probabilities and the band table it proposes, and a person certifies a published table for a limited time (`max_age_days`). A table that is not certified, or whose certification is revoked or too old, admits nothing on its own. The same measure reads across tenants through one named read that shows only the status. In agent quality suites, judged scores are reported next to the deterministic results and on the release manifest, and they never gate a release (ADR 0058, decision D9). Partial: the calibration store, certification and the reports are built; most families have a recorded run and none is certified for unattended admission. | 🟡 Partial |
| 60 | How is a rule proposed from evidence, and how do you know it generalises? | A pure, deterministic kernel (`ash_induction`, ADR 0096) searches a closed target IR for the candidate declarations that separate recorded cohorts: bounded proposers mutate terms, execution is budgeted by evaluation counts rather than wall clocks, survivors are ranked with a Boltzmann posterior that carries an explicit out-of-model share, and every candidate is validated by the IR's own checker — the kernel never evaluates code, only data. Generalisation is earned, not asserted: the four-way split discipline (Gate 0) keeps the optimise rows a learner may touch disjoint from the calibration rows a claim is earned on, publication refuses a colliding optimise hash, and the posterior stays `calibrated?: false` until a held-out split earns it through ADR 0041's path. Nothing adopts itself — a proposal is filed through the ADR 0079 machinery and a person activates. Built: the kernel, the Phase 0 `ash_rules` separator (`AshEnterprise.Induction.RulesSeparator`, planted-rule recovery with exact `AshRules.Evaluator.Set` parity over the KYC fact schema), and Gate 0 on the calibration and MDM proposal paths. Also built (2026-12-09, Phase 1): the closed mapping-operator search (`AshEnterprise.Induction.MappingOps`) recovering which `AshMdm.Mapping.Evaluator` operator turns a field's recorded source values into its target values, with exact-fit-or-nothing probability mass; and the match-rule structural search (`AshEnterprise.Induction.MatchRuleSearch`) ranking rule-set variants — base, each single-rule drop, the tuned set with each drop and its floored rules dropped — by held-out precision/recall lift through `AshMdm.Tuning.Split.measure/2`. Not built: the proposal filing that drafts either search's answer for a person, the DMN-table, agent-tools and disagreement-queue phases (docs/plans/ash-induction.md), the `ash_judgments` split extraction, and any calibration of the posterior on real cohorts. The loop is closed: a refuted candidate is recorded as digests with its refuting case, suppressed by key in later searches and surfaced on the reviewer's queue item (`InductionRefutation`, `Induction.Review`, the `:induction_proposal` kind), and a disputed predicate reaches a person only through a question the interview already asks (ADR 0076). The first library-learning instance mines the tenant's validated or active mapping operators as a prior (`Induction.Mining`), refuses an empty corpus, and records the corpus digest on anything it trained. Deferred by design: resolution spaces (only on a named caller) and the recognition policy (refused for now). | ✅ Shipped |
<!-- roadmap:questions-summary:end -->

</details>

The long form, with what each answer is proven by, is [`docs/QUESTIONS.md`](docs/QUESTIONS.md). The ⚪
rows are argued at length in [thesis 7](docs/manifesto/07-what-we-do-not-have.md).

## Getting started

```bash
devenv up -d                            # Postgres (with pgvector)
devenv shell -- mix setup               # deps, database, migrations
devenv shell -- mix ash_enterprise.seed # a tenant, a role, a user
devenv shell -- mix ash_enterprise.demo # the demo tenant: a business-unit tree, people, a clinic
devenv shell -- iex-server              # the app
```

**Nothing to configure for dev or test.** Both boot with built-in session and LiveView
signing salts (`config/dev.exs`, `config/test.exs`), so the commands above are the
whole first run. Those values are public. **Every other environment** (a production
release, or anything that runs `config/runtime.exs` in `:prod`) must set its own
`SESSION_SIGNING_SALT` and `LIVE_VIEW_SIGNING_SALT`, at least 32 characters each and
different from each other. The release refuses to boot, with a message naming the
variable, when one is missing, short, repeated or one of the built-in dev/test
values. Generate each with `mix phx.gen.secret 32`. Names only are listed in
[`.env.example`](.env.example).

**Starting a new application from this template?** Read
[`docs/BLEEDING-EDGE.md`](docs/BLEEDING-EDGE.md) first. Two dependencies are forks of
upstream packages, and 13 of our own packages are not on Hex yet. That page
says which, why, and the path back to a Hex release for each.

`seed` provisions the minimum — one organization, one business unit, one
administrator — which is what tests want and what a first run needs. `demo`
creates a tenant of its own (`clinic-demo`, administrator `demo-admin@example.com`) and fills it,
touching no other tenant, so it is safe on a database that holds real ones. Most of what this platform argues for is invisible against
a single row: grant depth needs a subtree to be measured over, and policies that
differ per actor need a second actor. Everything it creates goes through the
application's own actions, so the people it adds can sign in. Their password is the fixed
`password1234`, which only dev and test allow: in any other environment `seed` and `demo`
refuse to run without `--password-file PATH`. On an instance other people can reach, pass it
whatever the environment: the people get the password in that file, a random one is written
there (mode 0600) when it does not exist, and it is never printed. A re-run does not reset the
password of a person who already exists.

Sign in with the credentials the seeder prints, then visit:

| URL | What |
|---|---|
| `/app` | The launcher — every surface in the registry (`AshEnterprise.Surfaces`), grouped, Today leading; sign-in lands here (`/app/hub` and `/app/demo` redirect here) |
| `/app/mdm/import` | **MDM demo: import a customer CSV** (upload → AI-proposed mapping → activate → run) |
| `/app/mdm` | **MDM demo: steward queue** — side-by-side diffs awaiting confirm / reject / unsure (reject also in bulk) |
| `/app/mdm/golden` | **MDM demo: golden records** after the confirm, with their source identities and merge history |
| `/app/mdm/batches` | **MDM demo: import batches** as a board by status, each with its counts and staged rows |
| `/app/tasks` | Every process task waiting on you, as a board: claim, complete, delegate |
| `/app/processes` | The `mdm.steward_review` BPMN process the review candidates run (banding itself is a DMN table) |
| `/app/flights/stewardship`, `/app/flights/briefs` | Flight views: a process diagram with a marker on the step each run is on, moved live as the engine advances; `/app/flights` shows one run |
| `/agent` | Helper console — proposes changes for your approval, and shows or composes tables on request |
| `/app/users`, `/app/teams`, `/app/roles`, `/app/business-units` | A2UI surfaces derived from resource metadata |
| `/app/legacy-users` | The same, over a 2010-era Rails schema read through a compatibility view — and it updates when the old application writes |
| `/admin` | Zero-config admin over every resource (dev only) |
| `/canvas` | The domains, resources and relationships as one object graph, with the selected resource's surface beneath it (dev only) |
| `/clarity` | ER, class, policy and state-machine diagrams (dev only) |
| `/api/json/swaggerui` · `/gql/playground` | Interactive explorers for JSON:API (OpenAPI) and GraphQL (dev only; a release serves the APIs and `/api/json/open_api`, not the explorers) |

"Dev only" means compiled in when `dev_routes` is on, which `config/dev.exs` sets unless the
build has `DEV_ROUTES=false`. An instance that runs the dev configuration but is reachable by
other people should be compiled with `DEV_ROUTES=false` (and run with `FIXED_SEED_PASSWORD=false`).
It then serves none of `/admin`, `/dev/dashboard` and `/dev/mailbox`, `/clarity`, `/canvas`, the
two API explorers or the in-app `/ash_agent/mcp` tools, and the launcher and navigation drop
their links to them. The router reads the switch when it compiles, so set it in the
environment of every mix command that builds or runs that instance; Mix recompiles the router
when it changes.

**The MDM demo, end to end** (fresh DB): sign in as `demo-admin@example.com` /
`password1234` (or the password in your `--password-file`) — the demo tenant owns the demo data.

1. `mix ash_enterprise.demo` seeds the machinery and one in-flight import:
   a golden "Ann Existing" with a merged duplicate, and a review-banded
   match waiting at `/app/mdm`.
2. Upload any CSV at `/app/mdm/import`, click **AI proposal**, review the
   column mapping, **Validate & activate**, then **Run import**.
3. Low-confidence matches land at `/app/mdm`: **Confirm match** merges the
   staged record into its golden; **Reject match** keeps it a separate
   person (several at once, from a selection); **Mark unsure** records the
   verdict and leaves it open for a senior steward.
4. `/app/mdm/golden` shows the survivors and `/app/mdm/batches` the import
   itself; the screens link to each other.

The seeded review candidate is consumed once decided — re-run
`mix ash_enterprise.demo` to reseed one (it is idempotent otherwise).

## What it looks like

No markup was written for any of this. Every surface here is derived from the
same resource definitions: the screenshots are what you get for declaring a
resource, before writing any UI.

**The launcher** at `/app` is the shortest path through all of it, and the
place to start after seeding. It, the nav and the ACP command palette are all
derived from one surface registry, `AshEnterprise.Surfaces`.

![The demo hub, linking the strangler demo, the process modeller, the agents, the diagrams and the admin console](docs/screenshots/demo-dashboard.png)

**A2UI surfaces.** One page per resource, rendered from resource metadata. The
grid, the filter and the tasks are all derived; the actor and the tenant are the
only things the LiveView supplies, so each surface is filtered by exactly the
policies that guard the API.

What a surface offers is derived too, from the actions that exist. A resource
with an update action gets `Edit` on the row; one without gets `View` alone —
which is why `/app/legacy-users` below is read-only without anything in this
application saying so, the strangler read model having declared `defaults [:read]`
and nothing else. Pagination appears when there is another page to go to. A form
appears when you start a task, headed with which task it is, and its button says
what it will do.

What *is* declared is a dozen lines of layout intent per surface — which field is
the title, which is the status badge, what belongs in the metadata grid — because
a derived screen still has to be told what matters. Nothing in that declaration
is styling; A2UI's components carry no spacing or colour props at all, in any
version of the spec. Appearance comes from a CSS custom-property contract that
`assets/css/neobrutalism.css` maps onto the app's design tokens, so these pages
follow the same theme and the same dark/light toggle as the rest of the app
([ADR 0050](docs/adr/0050-neobrutalism-design-system.md)).

![The business-unit surface: seven units as a tree, each row showing its ancestry, with View and Edit per row and a Create business unit action](docs/screenshots/a2ui-business-units.png)

The same generator, three more resources — users, teams and security roles:

| Users | Teams | Roles |
|---|---|---|
| ![](docs/screenshots/a2ui-users.png) | ![](docs/screenshots/a2ui-teams.png) | ![](docs/screenshots/a2ui-roles.png) |

**The helper console.** Ask for an administrative change in plain language. The
model plans and returns a struct; it never holds the mutation, so there is no
tool for a prompt injection to reach.

Here it has interpreted *"Give dana@example.com the Auditor role"*. The names are
resolved **as you**, against records you are allowed to see — so a user you
cannot read comes back as "not found" rather than as a proposal referencing a
record you have no business knowing exists. Authorization is checked before this
card is rendered, so you are never asked to confirm something that will then
fail.

Approving executes it *as you*, through the same policies as the admin UI. The
audit row names the human who approved, not the model that suggested.

Interpreting a request needs a provider key. Everything after it — resolution,
authorization, execution, audit — is ordinary Ash code and does not, which is why
the flow is exercised end to end by the test suite without one.

Not every request is a change, and treating one as if it were is how people learn
to click past confirmations. Asked for a table, the console renders one of the
surfaces the application already declares — filtered by your policies before a
single row reaches the page, so there is nothing to confirm:

![The helper console showing the legacy users table, badged live](docs/screenshots/agent-surface-legacy-users.png)

When no declared surface fits, it composes one. What the model returns is a
**spec**, not UI: a resource name, field names, a sort. The server resolves every
name against a host-configured allowlist and runs the same verifiers the
compile-time DSL runs, so a spec naming a field that does not exist is refused
with an error rather than rendered blank:

![The helper console showing a table the agent composed, with only login and email](docs/screenshots/agent-composed-surface.png)

**A legacy write, showing up.** `legacy.users` is a simulated 2010-era Rails
schema this application does not own — `serial` primary key, no tenant column,
`acts_as_paranoid`, SHA1 passwords. One `ash_strangler` mapping turns it into an
ordinary resource here *and* emits an `AFTER` trigger that `pg_notify`s on
commit. A listener re-reads the row through Ash and dispatches a real
notification, so nothing downstream can tell which application wrote it:

![A legacy user row appearing in the browser moments after a plain SQL INSERT, with a banner saying another application changed these rows](docs/screenshots/legacy-live-update.gif)

Nothing there is staged: the row arrives from a plain `INSERT INTO legacy.users`
issued with `psql` — no Ash, no changeset, no HTTP request. See
[`priv/legacy/README.md`](priv/legacy/README.md) for the commands.

**Master data, end to end.** `/app/mdm/import` → `/app/mdm` → `/app/mdm/golden`
is the entity-resolution loop the ADR 0054 plan asked for, driven entirely
through the UI. Upload a CSV, let the AI propose the mapping (activation stays
a person's act), run the batch, and review-banded matches wait in the steward
queue as side-by-side diffs with survivorship winners:

![The import wizard's mapping step: the CSV columns mapped onto the golden Person record by the AI proposal, with the active mappings listed as data](docs/screenshots/mdm-import-mapping.png)

![The steward queue: a side-by-side diff of the staged record against the golden, with the survivorship winner highlighted and three person-gated acts — confirm, reject, and unsure (which keeps the candidate open for a senior steward)](docs/screenshots/mdm-steward-queue.png)

Confirming merges the staged record into its golden; the golden surface lists
the survivors, with the merge lineage itself answerable as data (`merged`,
`master_id`, the `SourceIdentity` XREF) rather than drawn:

![The golden record surface after the import and the steward's confirm: the imported people are goldens of their own, and the confirmed match folded into its survivor](docs/screenshots/mdm-golden-lineage.png)

**The object graph.** `/canvas` is the application's own structure: every domain,
every resource, and the relationships between them, derived from Ash metadata
alone. No record is ever a node — the graph is declared structure, not a query,
so opening it reads nothing.

![The canvas object graph: the application at the top, thirteen domains beneath it, and their resources below, joined by containment and relationship edges](docs/screenshots/canvas-graph.png)

Selecting a node resolves it server-side into a *naked object*: what it is,
where it came from, one `Ash.can?/3` per action with your actor, and the
*projections* it offers — the ways this application can show it. The graph
focuses on the selection and its immediate neighbours, and the object's own
A2UI surface opens underneath, so the thing you just pointed at is also the
thing you can now browse and edit.

Projections are where the object model stops being a diagram of the database.
Most are derived from the actions a resource declares — a read makes it
browsable, an update makes it editable — but some cannot be. A BPMN process
definition and a business unit have indistinguishable actions; what differs is
that this application ships bpmn-js and points it at one of them, which is a
fact about the host rather than the resource. So the host declares those
([ADR 0037](docs/adr/0037-projections-are-host-declared.md)), and every
projection that has somewhere to go renders as a link beside it. A process
definition offers `diagram` and opens in the modeller; approvals open in the
task list. None of those pages is a derived table, and until they were reachable
this way the whole process layer sat in the graph as objects with nowhere to go.

![The User resource selected: its neighbours highlighted and the rest of the graph dimmed, with the Users surface rendered below](docs/screenshots/canvas-selected-surface.png)

It is dev-only, behind the same flag as `/clarity`, and serves the same
audience.

**AshAdmin.** Every resource, every action, no configuration.

![AshAdmin showing the User resource](docs/screenshots/admin.png)

**GraphQL.** The schema — types, filter inputs, sort inputs, pagination — is
generated from the resources that opt into an `api_type`. Nothing in the list
below was hand-written.

![The GraphQL playground with the schema explorer open](docs/screenshots/graphql-playground.png)

## What is here

**A platform layer.** `AshEnterprise.Platform.Resource` is the base resource
every resource uses. Ownership, provenance, lifecycle, concurrency, tenancy,
audit, soft delete, telemetry and authorization arrive by inheritance — not by
per-resource discipline.

**Authorization as data.** A faithful implementation of the Dataverse security
model: `(role, privilege, depth)` rows evaluated as a **pure union of grants**,
with business-unit hierarchy, per-record sharing, and manager/position hierarchy.
`test/ash_enterprise/security/conformance_test.exs` is the truth table, and it is
the first thing to read when the model surprises you.

**A schema commons.** Entities derived from the Microsoft Common Data Model —
vendored at a pinned commit, resolved offline, committed as flat JSON. 43 CDM
entities plus 18 from the Dataverse table reference. Do not invent your nouns.

**Agents as first-class users.** The same Ash actions and policies back the web
UI, JSON:API, GraphQL and MCP. An LLM tool is a *declaration that an existing
action may be invoked*, not a parallel code path — which is why there is no
agent-specific authorization, and therefore no agent-specific authorization bug.

## Compliance engine

Compliance is **projected from events under an immutable rule bundle**
([ADR 0035](docs/adr/0035-compliance-is-projected-from-events.md)). Three
first-party packages carry it; this application wires them into one vertical
slice, customer KYC:

* **`ash_rules`** — the rule engine seam: a serializable rule IR, a
  fact-schema DSL, and evaluator behaviour. Rules are data with verifiers at
  admission, never quoted code.
* **`ash_compliance`** — the control plane and the data plane. Catalogs,
  profiles, waivers and rule-set revisions compile — through a fixed,
  non-negotiable layering precedence — into immutable, content-hashed
  `PolicyBundle` snapshots; findings project out of a compliance event log,
  and every evaluation is appended, pinning the bundle hash, the fact
  snapshot and the outcome. Missing evidence is `unknown`, never compliant.
* **`ash_strangler` (ledger)** — the change ledger the legacy trigger writes,
  and the drain that turns a legacy write into a canonical projection plus a
  KYC review in one transaction, attributed to the projection system actor.

The chain, end to end: **legacy write → ledger row → drain → canonical action
→ event → projector → finding.** The subject reads its own state back as
ordinary calculations (`kyc_status`, `compliant?`, `gap_count` on
`ProjectedUser`); auditors read the evaluation log, which no code path rewrites.

Run the demo program for the legacy estate's tenant:

```bash
mix ash_enterprise.compliance.seed   # catalog, layers, profile, one bounded waiver, active bundle
```

The admin surfaces live at `/app/compliance/*` (findings, evaluations,
bundles, rule sets, catalogs, profiles), behind the compliance door — the same
`(role, privilege, depth)` grant the rest of the security model resolves.

## Where this is going

The 🔵 rows above, sequenced. Each is an ADR you can read and disagree with rather than a promise, and
each had to clear one bar: **can the tool be handed a thin generated declaration and delegate
authorization back to `ActorContext`, or does it bring its own?** A tool with its own RBAC is a second
copy of the security model to keep synchronized, and synchronization jobs diverge silently in the
permissive direction.

<!-- roadmap:items:start -->
| Priority | Gap | Choice | Status | ADR |
|---|---|---|---|---|
| 1 | Approvals and maker-checker | ash_bpmn — no external engine | ✅ Shipped | [ADR 0015](docs/adr/0015-approvals-stay-in-ash.md) |
| 1 | Audit retention, partitioning and erasure | Time-partitioned hot/cold split; erasure by crypto-shredding | 🟡 Partial | [ADR 0024](docs/adr/0024-audit-retention-and-erasure.md) |
| 1 | Business rules and decision tables | ash_decisions — DMN, engine adopted not written | 🟡 Partial | [ADR 0028](docs/adr/0028-decisions-are-dmn.md) |
| 1 | Control mapping and evidence | Generated from the ledger; SOC 2, ISO 27001, GDPR | 🟡 Partial | [ADR 0021](docs/adr/0021-control-mapping-is-generated.md) |
| 1 | Data ingestion | Meltano (MIT); Airbyte as the fallback | 🟡 Partial | [ADR 0010](docs/adr/0010-meltano-for-ingestion.md) |
| 1 | Enterprise identity: SAML, OIDC and SCIM | Federate to the enterprise IdP over OIDC today; SAML and SCIM as planned strategies on the same seam | 🟡 Partial | — |
| 1 | Integration hub — avoiding M×N | Nango for the provider edge only | 🟡 Partial | [ADR 0011](docs/adr/0011-nango-as-integration-hub.md) |
| 1 | Legacy migration, process modelling and decisions as platform extensions | ash_strangler + ash_bpmn + ash_decisions, first-party | ✅ Shipped | [ADR 0009](docs/adr/0009-strangler-and-bpmn-are-first-party.md) |
| 1 | Lineage and provenance | OpenLineage, kept in-app; a backend is optional | 🟡 Partial | [ADR 0012](docs/adr/0012-openlineage-and-marquez.md) |
| 1 | Rules and compliance as data | ash_rules (rule IR + swappable evaluators) and ash_compliance (governed layering compiled to immutable bundles, findings projected from events) | ✅ Shipped | [ADR 0035](docs/adr/0035-compliance-is-projected-from-events.md) |
| 2 | AI governance: what leaves the tenant boundary | Metadata-only call record stamped with the tenant; the tenant's recorded sub-processor opt-in enforced at the one model-call guard | 🟡 Partial | [ADR 0026](docs/adr/0026-ai-governance-is-disclosure.md) |
| 2 | API versioning and deprecation | ash_api_versioning | 🔵 Planned | [ADR 0019](docs/adr/0019-api-versioning-as-presentation-contract.md) |
| 2 | Break-glass and impersonation control | In-Ash: a session resource with a stated reason | 🟡 Partial | — |
| 2 | Data catalog and governance | OpenMetadata (DataHub is the closer call it looks) | 🔵 Planned | [ADR 0013](docs/adr/0013-openmetadata-as-catalog.md) |
| 2 | Issued documents that hold up later | ash_paper: a document rendered from recorded inputs; questions derived from requirements; changes measured against issued documents | 🟡 Partial | [ADR 0067](docs/adr/0067-a-document-is-a-pure-function-of-recorded-inputs.md) |
| 2 | Log shipping, review and alerting | Structured export to the customer's SIEM; SigNoz for ours (ADR 0065) | 🟡 Partial | [ADR 0025](docs/adr/0025-log-shipping-and-review.md) |
| 2 | Pseudoanonymization of production data | ash_greenmask — config generated from the resource declarations (greenmask, Apache-2.0, adopted not written). Adopted here: greenmask.yml is generated, gated by --check, and drilled in CI | 🟡 Partial | [ADR 0032](docs/adr/0032-anonymization-config-is-generated.md) |
| 2 | Reporting and embedded analytics | Apache Superset over Metabase | 🔵 Planned | [ADR 0014](docs/adr/0014-superset-over-metabase.md) |
| 2 | SLOs, disaster recovery and incident response | Committed RPO/RTO with a tested restore; error budgets | 🟡 Partial | — |
| 3 | Bulk import and export | Ash bulk actions over a staged upload | ✅ Shipped | — |
| 3 | Data inventory, classification and sub-processors | Derived from resource metadata, not maintained by hand | 🟡 Partial | — |
| 3 | Feature flags and progressive delivery | Tenant flag rows resolved into ActorContext (FunWithFlags and Unleash not adopted) | 🟡 Partial | [ADR 0072](docs/adr/0072-ash-native-tenant-flags.md) |
| 3 | Observability backend | SigNoz and GlitchTip | 🟡 Partial | [ADR 0065](docs/adr/0065-signoz-and-glitchtip-observability-backends.md) |
| 3 | Outbound events and subscriptions | An Ash notifier over the existing event log | 🟡 Partial | [ADR 0075](docs/adr/0075-outbound-webhooks-are-a-declared-operation.md) |
| 4 | Master data and entity resolution | In-Ash resolution over CDM resources | 🟡 Partial | [ADR 0054](docs/adr/0054-mdm-stewardship-is-system-one.md) |
| 4 | Performance at enterprise data volumes | A seeded large tenant and a query budget | 🟡 Partial | — |
| 4 | SBOM and build provenance | CycloneDX SBOM; attested builds | 🟡 Partial | — |
| 4 | Zero-downtime deploys and reversible migrations | Expand/contract, proven by a two-version test | 🟡 Partial | — |
<!-- roadmap:items:end -->

Two strong products lose on that bar outright. **Metabase**: row-level security sits behind the paid
tier even when self-hosted, so adopting it would put the authorization thesis behind a paywall.
**Camunda and Flowable**: a workflow engine is a second identity and assignment model, and it expresses
maker-checker as a deny rule — which non-negotiable 2 forbids.

Two expected answers were reversed by checking them, and both reversals are in the ADRs rather than
quietly dropped. Unleash lost to `FunWithFlags` once its Elixir SDK turned out to draw ~151 downloads a
month against ~1M, and the end-of-life everyone cites attaches to Edge OSS rather than the server. And
the catalogue choice is far closer than it looks: OpenMetadata needs Elasticsearch as well as Postgres,
its OpenLineage ingest is a Kafka consumer rather than an HTTP endpoint, and it has *more* GitHub stars
than DataHub — so the cheap upgrade path from Marquez is DataHub, not OpenMetadata. ADRs 0012 and 0013
do not compose as neatly as the pairing suggests, and both say so.

The reasoning, the sequencing and what stays deliberately open is [`docs/ROADMAP.md`](docs/ROADMAP.md).

## Non-negotiables

1. Every resource uses `AshEnterprise.Platform.Resource`. Opting out is explicit
   and greppable, never silent.
2. **Never use `forbid_if` for row access.** The model is a pure union; one
   `forbid_if` reintroduces order-dependence.
3. **Policy checks never query.** Everything is precomputed once per request into
   `ActorContext`. A check that queries is a bug, not a slow path.
4. Run `mix ash.codegen` after changing a resource. Drift is a CI failure.
5. Never edit `priv/cdm/schemaDocuments/` — vendored CC-BY-4.0 content.
6. **An external tool consumes `ActorContext`; it never keeps its own copy.** A
   service with its own RBAC, tenancy or audit trail is a second security model
   to synchronize, and synchronization diverges silently in the permissive
   direction. Removing such a service must degrade a feature, never break the app.

## Documentation

| Where | What |
|---|---|
| [`docs/QUESTIONS.md`](docs/QUESTIONS.md) | **The ledger** — every question, our answer, and what proves it |
| [`docs/COMPLIANCE.md`](docs/COMPLIANCE.md) | **The control map** — SOC 2, ISO 27001 and GDPR controls, and the test that proves each |
| [`docs/ROADMAP.md`](docs/ROADMAP.md) | Where the gaps go, in what order, and what each choice beat |
| [`docs/DOMAIN-MAP.md`](docs/DOMAIN-MAP.md) | **The domain map** — bounded contexts, capability planes, and the edges between them, generated from `docs/domain-map.json` |
| [`docs/HANDOFF.md`](docs/HANDOFF.md) | **Start here in a new session** — current state, and findings that cost time to discover |
| [`docs/manifesto/`](docs/manifesto/00-index.md) | The eight theses, including [what we do not have](docs/manifesto/07-what-we-do-not-have.md) |
| [`docs/adr/`](docs/adr/README.md) | Decision records, with the reversal path for each |
| [`docs/BLEEDING-EDGE.md`](docs/BLEEDING-EDGE.md) | **Forks and unreleased packages** — what is not a Hex release, and the path back for each |
| [`docs/plans/`](docs/plans/) | Specifications: strangler-fig migrations, process modelling, API versioning |
| [`docs/roadmap.json`](docs/roadmap.json) | The source every status table above is generated from |
| `AGENTS.md` | Generated from dependency usage rules — do not edit the generated sections |
| `.claude/skills/` | Task-specific guidance for AI agents |

## Honest limits

Read [thesis 7](docs/manifesto/07-what-we-do-not-have.md) before committing to
this stack. The ⚪ rows above are the short version: no WebAuthn or SAML, no
column-level security actually declared, no retention or erasure story for an
append-only audit log inherited by every resource, no content i18n, and no
Dialyzer certainty against Spark-generated code. Each is named rather than
glossed, and the last two paragraphs of thesis 7 explain why naming them is the
only commitment worth making about gaps.

**Thesis 4 currently claims field policies that `lib/` does not
contain.** The claim is being corrected rather than quietly implemented.

## Licence

MIT — see [`LICENSE`](LICENSE). Two vendored corpora are excluded and carry their
own terms (see [`NOTICE.md`](NOTICE.md)): `priv/cdm/schemaDocuments/` is Microsoft's Common Data Model under
CC-BY-4.0, and `priv/cdm/resolved/dataverse_*.json` derives from Microsoft's
Dataverse table reference. Attribution is required for both; see
[`priv/cdm/ATTRIBUTION.md`](priv/cdm/ATTRIBUTION.md).

This is a template, not a product. Clone it, delete what you do not need, and
keep the shape.
