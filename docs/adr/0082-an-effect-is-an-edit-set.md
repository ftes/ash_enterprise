# ADR 0082 — An effect is an edit set: pure previews, a declared write footprint, and the edits in the review packet

- **Status:** accepted, partly built (2026-12-19, amended three times; the record-edit half of the review packet is built, the file half, the approval binding and the pure previews are not): decisions 1 and 5 to 7 (the edit shape, the declared write footprint and its checks, never refused at runtime) and decision 8 (the review packet's `edits` section, with an approval binding a keyed digest of the edit set) are accepted. The library half of 5 to 7 is merged as ash_agent pull request 90; this application pins it, declares `edits` and fails its suite on an undeclared write, and shows the record edits in the review packet. Decisions 2 to 4 (pure previews, no rollback, the preview test) stay proposed. See the amendments at the end.
- **Date:** 2026-11-19
- **Related:** [ADR 0002](0002-ash-events-over-paper-trail.md) (one central audit log),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (governed invocation, the target digest),
  [ADR 0057](0057-actions-declare-their-effects.md) (the effects declaration),
  [ADR 0058](0058-agent-quality-and-releases.md) (effect-free evaluation, and why it is not a rolled-back transaction),
  [ADR 0059](0059-version-number-is-an-optimistic-lock.md) (`version_number` as an optimistic lock),
  [ADR 0062](0062-planning-proposes-declarations-and-people-commit.md) (planning proposes, people commit),
  [ADR 0073](0073-secured-columns-are-grants.md) (secured columns),
  [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md) (a proposal is fenced, checked and remembered),
  [manifesto 03](../manifesto/03-authorization-is-data.md) (authorization is a union of grants)

## Context

A person who approves an act is shown what was asked for, not what it would write. The review packet
(`AshEnterprise.Execution.ReviewPacket`) shows the target, its effects declaration, the arguments, the approval digest,
whether the approval is still current, the evidence and the decisions. An approval binds the arguments
([ADR 0055](0055-consequential-acts-are-governed-invocations.md)), and the reviewer is left to work out from them which
rows change and how.

Two pieces are missing, and each is useful without the other.

**Nothing says what an action may write.** The effects declaration
([ADR 0057](0057-actions-declare-their-effects.md), `AshAgent.Effects.Effect`) says whether an action is read-only,
destructive, idempotent or open-world, and who approves it. It has no field for the resources it writes. An action's
own resource is obvious; the rest is not. A change module, a hook or a generic action's implementation can call any
other action, and an inline signal listener writes inside the emitter's transaction. A reviewer, a model map or an
impact check cannot find those writes without reading the code.

**Nothing computes the writes before they happen, except in two places.** Verified on 2026-11-19:

- **Planning** turns a candidate's sealed solver result into task assignments (`Planning.Lowering.assignments/2`),
  and `Candidate.apply` writes exactly those through `Canonical.Task`'s `:schedule` and `:unschedule` actions, after
  rechecking each source row's `version_number` (`Planning.Changes.ApplyCandidate`). The assignments are computed
  without writing anything. They are not shown as edits.
- **Master data** computes what a merge would resolve to, "written to nothing" (`Mdm.Refold.preview_merge/4`), and the
  merge itself uses it (`Mdm.Changes.MergeInto`).

`Intervention.simulate` (`Execution.Actions.SimulateRerun`) answers whether a rerun is allowed and what it would wait
for. It does not compute writes.

The other way to see what an action writes is to run it in a transaction and roll the transaction back. This
repository has already declined that once: an evaluation run "does not use a rolled-back transaction, because
`before_transaction` hooks and notifiers fire anyway" ([ADR 0058](0058-agent-quality-and-releases.md)). Other things
escape a rollback too:

- `before_transaction` and `after_transaction` hooks run outside the transaction, and an outbound call made in one
  stays made.
- PostgreSQL never reclaims a `nextval` when its transaction aborts.
- Work handed to another process (a job, a signal delivered other than inline, a message) is not undone with it.
- The action runs with the authority to write. Run as the reviewer, a reviewer who may not make the write sees a
  refusal instead of a preview. Run as anyone else, the preview shows the reviewer what that other actor's grants
  can see.

## Decision

**An effect is described as an edit set. An action declares the resources it may write. A target that can compute
its edits without running declares a pure preview, and the review packet shows the result. Nothing is previewed by
running the action and rolling it back. The write footprint is checked by tests, CI and telemetry, and never refused
at runtime.**

1. **An edit set is a list of record edits.** Each edit says:

   | Key | Meaning |
   |---|---|
   | `resource` | the Ash resource written |
   | `record_id` | the primary key; `nil` for a create whose key is assigned when it runs |
   | `action_type` | `create`, `update` or `destroy` |
   | `action` | the action that makes the write |
   | `changes` | per attribute, `old` and `new`; on a create `old` is absent, and on a destroy `changes` is empty |

   These are the fields the audit log records for every write (`resource`, `record_id`, `action`, `action_type`,
   `changed_attributes`; [ADR 0002](0002-ash-events-over-paper-trail.md)), plus the old value. That is what lets
   decision 4's test compare a preview with what the apply recorded. A link is not a separate kind of edit. A link
   that is a foreign key is an update of that attribute, and one through a join resource is a create or a destroy of
   the join row. A surface names it as a link from the relationship declaration.

   An edit set is a description and is never applied. Applying runs the action, which re-authorizes and rechecks
   its preconditions. That is why the shape is not a JSON Patch (RFC 6902): a patch is an instruction to apply, and
   its `test` operation would turn a reviewer's view of an old value into a write condition.

   It is plain data, encodable as JSON, so a package can produce one without depending on another.

2. **A pure preview never runs the action.** A target may declare a preview: a function of the action's input and
   records it reads as the viewer. It writes nothing, opens no transaction, calls nothing outside the application,
   and runs none of the action's changes, hooks or notifiers. Given the same input and the same records, it returns
   the same edit set.

   A target without a declared preview has no preview. "No preview" is never shown as "no changes": an empty edit
   set means that a preview ran and computed no edits.

3. **No rolled-back preview.** The escape channels in the Context rule it out, for the same reason as in
   [ADR 0058](0058-agent-quality-and-releases.md). A general preview by rollback would need its own ADR. That ADR would
   have to inventory every escape channel per target and run the preview with `authorize?: true` as the viewer. It is
   not planned.

4. **A preview is tested against its apply.** Each target with a preview has a property test. On the same records,
   the edit set the preview returns must equal the writes the apply makes, compared through what the apply recorded
   in the audit log. A preview must also stay inside the action's footprint (decision 5).

   Where it can, the action writes what its preview computed, from the same pure function, so the two cannot drift.
   Planning already works this way: the assignments `Candidate.apply` writes are the ones lifted from the sealed
   result.

5. **An action declares its write footprint.** The effects declaration gains `edits`, a list of resources and the
   action types the action may run on them. Planning's apply, if it were declared, would read:

   ```elixir
   effects do
     action :apply, kind: :edit, approval: :none, intent: :execute,
       edits: [{AshEnterprise.Canonical.Task, [:update]}]
   end
   ```

   The parts that can be derived are added without being declared:
   - the action's own resource and type;
   - the destinations of its `manage_relationship` changes, with every type their options allow;
   - the resources and action types of inline signal listeners;
   - foreign keys whose `references` delete or nilify rows in the database.

   The declaration covers the rest: writes made by change modules, hooks and generic action implementations that
   call other actions. A footprint names resources and action types, not action names. It is what a reviewer reads
   ("updates Task"), and it survives renaming an action. Writes made in another process belong to whatever runs them.

6. **The footprint is checked by tests, CI and telemetry.**
   - **A verifier** refuses an `edits` entry that names something other than an Ash resource, or an action type the
     resource does not have. Like the other effects verifiers, it fails `mix compile --warnings-as-errors`.
   - **A test helper** runs a function and fails if any write made through an Ash action in that process falls
     outside the footprint. It reads Ash's own write telemetry (`create`, `update`, `destroy` and their bulk forms).
     The platform's own machinery (the audit log, the lineage store, the invocation row the executor writes) is a
     fixed list the host passes once, reviewed as code. A preview runs under the same helper with an empty
     footprint.
   - **CI** on `ci/**` runs the governed targets' tests under the helper. An undeclared write fails the branch.
   - **Telemetry.** While the invocation executor runs a target, a write outside its footprint emits a telemetry
     event naming the target, the resource and the action type. It never carries values. The write goes ahead.

7. **The footprint is never refused at runtime.** There are three reasons:
   - A footprint describes code. It is not a permission. Who may write what is the union of grants
     ([manifesto 03](../manifesto/03-authorization-is-data.md)). A runtime refusal would be a second, subtractive
     authorization model, which is what the rule against `forbid_if` keeps out.
   - The observation is incomplete (see Consequences). A refusal would promise a guarantee the check cannot keep, and
     it would fail closed exactly when a declaration is out of date, turning a stale line of DSL into an outage.
   - The fix for a wrong footprint is a one-line declaration. The place to catch it is before merge.

8. **The review packet carries the edit set for targets with a pure preview.** The packet gains an `edits` section
   between `arguments` and `digest`. It is computed when the packet is read, as the viewer, from the invocation's
   recorded arguments, and it is never stored. It says what the act would write if it ran now, and when that was
   computed. Its values follow the packet's existing rule that what cannot be established is unknown, never empty:
   - `{:ok, edit_set}`;
   - `:no_preview` for a target that declares none;
   - `{:unknown, reason}` for arguments that were erased or cannot be read, a record the preview could not read, or a
     preview that raised.

   An old or new value the viewer may not read is carried as hidden (`%Ash.ForbiddenField{}`, as
   [ADR 0073](0073-secured-columns-are-grants.md) reads a secured column). It is never shown as `nil`. The `target`
   section already shows the effects declaration, so the footprint appears there. The same edit set is what the
   planning, steward and proposal forms show for a pure-preview act that is not an invocation.

## Does it consume ActorContext?

The footprint does not. Like the rest of the effects declaration
([ADR 0057](0057-actions-declare-their-effects.md)), it is compile-time DSL that states what an action does, not who
may do it.

A preview reads as the viewer, through the same policies as any read built from the viewer's `ActorContext`, and adds
nothing to it. A reviewer who may not read a record the act would change sees that record's values as hidden, or
the section as unknown. They never see more than their grants allow.

No policy check gains a query, and nothing here is a `forbid_if`: the footprint never decides access, and a preview
is a read.

## Consequences

- A reviewer of a target with a pure preview sees the rows and values the act would write. For any other target,
  they see its footprint and "no preview", never an empty list.
- **A footprint can miss writes, and the check says which kinds it cannot see.**
  - Writes not made through an Ash action: a raw `Repo` call, a SQL statement, a database trigger. For example, a
    change on the business unit resource rewrites its subtree's paths with one SQL `UPDATE`
    (`Accounts.Changes.MaintainBusinessUnitPath`). Those rows are the action's own resource, so the footprint holds,
    but the helper never sees them.
  - AshCredo ships a `RepoCallInResource` check that flags a raw `Repo` call inside a resource. It is off by default,
    and this repository does not turn it on.
  - Database cascades are covered by derivation from `references`, not by observation.
- **The target digest changes when a target gains `edits` or a preview.** Its effects declaration is part of the
  target digest ([ADR 0055](0055-consequential-acts-are-governed-invocations.md)), so pending approvals for that
  target go stale once. The new keys are written into the digested map only when set, as `posture_floor` is. A
  target that declares neither keeps its digest.
- A preview is per-target work. Unless it shares its function with the apply, it is a second copy of the action's
  logic. The property test in decision 4 keeps the two in step and fails when they drift.
- A packet with an `edits` section costs one preview per read: reads as the viewer, no writes, no lock.
- An edit set computed when the packet is read can differ from what runs later. Preconditions on named subjects
  ([ADR 0059](0059-version-number-is-an-optimistic-lock.md)) refuse a run whose subject moved, and other rows can
  still change in between.

## Reversal

To drop the review packet's section, remove one section from `ReviewPacket`; nothing is stored. To drop the
footprint, remove `edits` from the declarations. The verifier, the helper and the telemetry handler then have nothing
to check, and target digests return to what they were before (pending approvals go stale once more). Previews are
ordinary functions and can stay as advice on the forms. Adopting a rolled-back preview is not a reversal of this
record; it needs the separate record that decision 3 describes.

## Not decided here

- (Decided on 2026-12-18, see the second amendment: an approval binds a keyed digest of the edit set the approver
  was shown.)
- Footprints by action name rather than by action type.
- A general preview by rollback (decision 3).
- Revert and compensation; `compensate_with` stays reserved
  ([ADR 0057](0057-actions-declare-their-effects.md)).
- Turning on AshCredo's `RepoCallInResource` check here.

## Amendment 2026-12-18: what is settled, what is built, what is open

Read against the code on 2026-12-18 (this repository at `630e677b`, `ash_agent` at `cde00b76`).

**What the record had right, now shown by code.** Decisions 5 to 7 asked for `edits` on the effects declaration, a
verifier, a test helper that reads Ash's write telemetry, and a telemetry event at run time that never refuses. Ash
does emit `[:ash, domain, create | update | destroy | bulk_*]` events carrying the resource and action name
(`Ash.Tracer.telemetry_span`), and Ash exposes how a `manage_relationship` change writes
(`Ash.Changeset.ManagedRelationshipHelpers`). The library half is written in `ash_agent` pull request 90, with its
tests. These parts of the record changed in the writing, and the record follows the code:

- The helper is `AshAgent.Effects.Footprint.assert_within!/5` (with `observe/2`, `check/5`, `derive/2` and
  `watch/4`), not a separate test module, and it raises `Footprint.Violation`.
- What is derived without a declaration is the action's own resource and type and the destinations of its
  `manage_relationship` changes, read through Ash's own helpers. **Inline signal listeners and foreign-key deletes or
  nilifications are not derived yet**; decision 5's list is a target, and until they are derived they go in `edits`.
- Observation sees the calling process only. Bulk update and destroy events carry no resource module, so it is
  resolved from the domain and resource short names. A write that fails validation is still listed.
- The run-time event is `[:ash_agent, :footprint, :undeclared]` (`count: 1`; `target`, `resource`, `action_type`; no
  values). The platform's own machinery is the invocation section's `footprint_machinery`, a list of resources the
  host sets once. This application sets none yet.
- The domains observed are the target resource's domain and those of its OTP application. A host with domains in
  another application does not see their writes.
- `Effect.to_map/1` writes `"edits"` only when declared, so a target without it keeps its digest, as decision 5 wanted.
  A target that gains `edits` goes stale once, as the Consequences already say.

**What is not built here.** Nothing in this application declares `edits` yet, sets `footprint_machinery`, or runs its
governed targets under `assert_within!` in CI (decision 6, third bullet). Previews (decisions 2 to 4) exist only as
the planning and master-data computations the Context names; no target declares one. The review packet has no `edits`
section (decision 8).

**An edit set and a coder's changes are not the same thing.** Decision 1 defines an edit set as edits to Ash
records. A coder child mission (ADR 0056) changes files in a workspace; its `ToolCall.paths` names the files and
nothing holds a diff. Neither this record nor ADR 0056 says whether a mission's edit set is a list of file changes,
a list of record edits, or both. Nothing was built for it, because a shape chosen here would be a guess. It is
listed below.

**Open, for the owner of this record.**

1. The review packet gains an `edits` section (decision 8). That changes a documented contract: what an approver
   is shown, and what the packet's readers can rely on.
2. Whether an approval binds a digest of the edit set the approver saw (already under "Not decided here"). It would
   change what an approval means.
3. What a coder child mission carries: a file-level edit set (path, old and new content or a patch, a stated base),
   record edits, or both, and whether it is stored on the mission or computed from the workspace when read.
4. Whether a target's footprint, once declared, is shown to a reviewer in the packet's `target` section as it stands
   (decision 8 says so; no packet reads it yet).
5. Deriving signal listeners and foreign-key effects (decision 5), which needs a reader over the listener
   declarations that does not exist in `ash_agent` yet.

## Amendment 2026-12-18 (second): the edit set, its source and its digest

The owner decided three things on 2026-12-18. This amendment records them and the reading of the code behind them.
Nothing here is built.

**Decided.**

1. **An edit set has two parts, read from where each change is already recorded.** Record edits come from the audit
   log. File edits come from the workspace. Neither is rebuilt from tool calls.
2. **The review packet gains an `edits` section** (decision 8 is accepted for both parts). Target digests move once
   when it lands, as the Consequences already say.
3. **An approval binds a keyed digest of the edit set the approver was shown.** An apply that would write something
   else is stale, and fails closed.

Decisions 2 to 4 (pure previews, no rollback, the preview test) stay proposed.

**Record edits.** `AshEnterprise.Audit.EventLog` already holds every create, update and destroy on a platform
resource, with the resource, the record, the action type, the actor, the changed attributes (sensitive values are
`nil`) and `metadata["correlation_id"]`. The agent runtime runs a run's work under that run's correlation id
(`AshEnterprise.Execution.AgentRuntime`), and `Run.start` records it. So a run's record edits are the audit events
carrying its correlation id. `AshAgent.Effects.Footprint.undeclared/3` is public and takes a list of
`%{resource:, action:, type:}`, so the host maps those events to writes and compares them with the declared
footprint. The library needs no change, and `observe/2` stays what it is: an in-process capture for tests and CI.

What this does not give, and the packet must say:

- **Only what carries the correlation id.** A process the run starts does not inherit it
  (`AshEnterprise.Platform.Correlation` does not propagate across processes). A write made there is missing, not
  absent. The packet shows a gap in that case, never "no edits".
- **Only audited resources.** A resource with `audit?: false` writes no event.
- **The chain is per tenant.** Its head moves with every other write in the tenant, so the head is not what an
  approval binds. The approval binds a digest over the run's own events (their ids and row hashes, in sequence order).
  The chain, verified by `mix ash_enterprise.audit.verify`, is what proves those rows were not altered.
- **Not checked against data.** The reading above is of the code. No run's events have been counted.

**File edits.** A coder child mission works in a git workspace. Its edit set is the changed paths and a digest of the
patch (the branch against its stated base), read when the run completes. The paths are compared with the mission's
write scope, which the approver already granted. The patch text is stored as a sealed attribute under the run's
erasure scope, as `ToolCall.args` and `result` are (AshCloak with `SealUnderScope`), on the run's `Checkpoint`. The
per-call before and after digests of the harness move from process memory to the `ToolCall` journal.

**The digest is keyed.** `ash_provenance` refuses a bare content digest: it must be keyed under the subject's erasure
scope, because a bare digest of known content can be guessed. The approval's digest of an edit set, record and file
parts together, uses the key of `AshEnterprise.Execution.DigestKey`. For the same reason, `ash_storage`'s blob
checksum (a bare SHA-256 on the row, over unsealed bytes) is not what an approval binds, and `ash_storage` is not a
dependency of this decision. It stays an option for large patches, if the sealing question for blob bytes is solved
first.

**What was considered and left out.**

- `ash_open_lineage` emits one OpenLineage event per action with structural names only, and joins the audit trail by
  the same correlation id. It is the cross-run view of footprints. It carries no ids or values, so it cannot be the
  edit set.
- `ash_events_projections` folds events into read models. The edit set needs the events, not a fold of them.
- Temporal reads and `ash_versions` give a semantic before and after for a record whose resource is temporal. That
  is a richer view for a reviewer where it exists. Most platform resources are not temporal, so it cannot be the
  source.
- `ash_evidence` and `ash_signatures` hold document versions and signatures over them. A patch is not a document a
  person signs.

**Still open.** Answered in the third amendment below.

## Amendment 2026-12-19 (third): the three open items are decided

1. **The packet also shows each record, read as the viewer can read it at review time.** The owner asked for the
   record as it stood at the run's end. That is not possible here: no resource is temporal, so nothing can read a
   record as of an earlier instant. The changed attributes in an event say what moved; the packet adds the record
   as the reviewer's own actor reads it when the packet is read, so a secured column the reviewer may not see
   stays hidden (ADR 0073). A record destroyed in the run shows as destroyed. The approval's keyed digest covers
   the edit set as listed (event ids and row hashes, as decided above); the record read is shown and is not part
   of the digest, because it can move after the run. A run-end read becomes possible only for a resource that is
   made temporal.
2. **A file edit is a patch set, not one patch.** A run's file edits are stored as several sealed patch files, one
   per changed path (or per group of paths, when a rename pairs two). Each is sealed under the run's erasure scope
   like the single patch before it, and the edit set's digest is taken over the ordered list of per-file digests.
   A large change then costs the files it touches, and the packet can show or withhold one file at a time. A single
   file larger than the limit is stored as its path, its before and after digests and a "too large to show" marker,
   never silently truncated. The limit itself is a host setting, set when the sealing is built.
3. **Signal listeners and foreign-key effects are derived** by `AshAgent.Effects.Footprint.derive/2`, so a
   declaration does not have to name them. A write that is neither declared nor derived is reported as undeclared,
   as before.

What is built and what is not, at 2026-12-20:

- **Built (#558, #559).** The host pins the write footprint and declares `edits` on the governed targets, lists the
  audit log and the execution tables as `footprint_machinery`, and fails its suite on an undeclared write. The
  packet has an `edits` section: record edits from the audit log, each record as the viewer reads it now, the
  footprint, a coverage line, and a keyed digest of the run's events.
- **Not built.** The patch set (the sealed per-file store), file edits in the packet, binding the keyed digest into
  the approval, the pure previews, and the derivation of signal listeners and foreign-key effects (the package's
  `derive/2` returns the action's own resource, `manage_relationship` destinations and declared edits only, so
  those are still declared by hand).

Point 3 above was decided as a direction; `derive/2` does not do it yet.

## Amendment 2026-12-19: the host half, built in two steps

**Step one (merged).** The application pins the package's write footprint, lists the audit log and the execution
journal as `footprint_machinery`, declares `edits` on the governed targets the suite found writing past their own
resource, and fails the suite on an undeclared write. Those targets' digests moved once.

**Step two (merged, #559).** The review packet has an `edits` section (`AshEnterprise.Execution.EditSet`, shown as
`review_edits` beside the task): the record edits read from the audit log by the run's correlation id, each record as
the viewer reads it now, the footprint with undeclared writes flagged and never blocked, and a coverage line. A set
that could not be read whole, or whose run has not run yet, says `Incomplete` and why; an empty read is a gap
(`no_events`), never "no edits". The keyed digest (events' ids and row hashes in sequence order, under
`AshEnterprise.Execution.DigestKey`) is shown only when the set is complete.

Not built, and why:

- **File edits.** Nothing stores a patch: the workspace row holds a path and a ref, and `Checkpoint` has no patch
  attribute. A run that has a workspace says its file changes are not recorded. Sealing per-file patches under the
  run's erasure scope needs a column, so a migration, which waits for the owner's deploy decision.
- **The record at the run's end.** Records are read as the viewer reads them now. No resource here is temporal, so
  a read at the run's end is not available.
- **Binding the digest into the approval's decision.** The digest is shown with the set. The approval row binds the
  request's digest before the run, and carries no place for a digest of what the run later wrote, so binding it is a
  column on the approval, also waiting for the owner.
- **A run that spawned processes.** A write from a process that did not inherit the correlation id is missing, not
  absent, and cannot be detected from the log. The section says only what carries the id.

## Amendment 2026-12-20: the patch set and the bound digest, written and waiting on the migration

The patch set and the approval's bound digest are written in code and need one migration
(`exec_agent_file_patches`, and `approved_edit_set_digest` on `exec_invocations`, both additive). Until the owner
says yes to that migration and it is deployed, the status of decisions 1 and 8 is "written, not deployed".

- **`AshEnterprise.Execution.FilePatch`** keeps one row per changed path of a run: the path, the kind of change, the
  counts, a keyed digest, the unified diff sealed under the run's erasure scope, and a `too_large` marker with the
  before and after blob digests for a file over `AshEnterprise.Execution.FilePatches.limit/0` (256 KiB by default,
  `config :ash_enterprise, :file_patch_limit`). It is local, with a `# GAP:` and `ash_agent` issue 92; it moves to
  the package at the second use.
- **`EditSet`** lists the files with their digests and whether each path is inside the mission's write scope
  (`yes`, `no`, or `unknown` when the run has no mission or the mission names no paths), reads one file's patch on
  demand as the viewer, and takes the digest over events and ordered per-file digests with the engine's authority, so
  it is the same for every reader. A viewer who may not read every edit is told so and is not offered the digest.
- **The approval binds the digest** when the run's edits already exist to be read: `ReadApproval` records
  `approved_edit_set_digest` when the decision is applied, and a later application finds the row `stale`
  (`edit_set_changed`, or `edit_set_unreadable` when the set can no longer be established) if the digest read now
  differs. A request approved before it ran has no edits to bind and binds nothing. The binding is made when the
  decision is applied, not from the digest the approver was looking at: carrying the seen digest through the task's
  approve door would need a field on the task and is not built.
- **Still not built.** The writer of the patch set (the workspace layer that takes the diff when a run completes and
  calls `FilePatches.record/4`), the per-file "show" control on the surface, and the pure previews.

## Amendment 2026-12-20 (second): the workspace tool layer and the journal's digests

A coder run now has a place to work and tools to work with, and each call is journaled.

- **`AshEnterprise.Execution.Workspaces`** clones a local source repository into `<root>/<run id>` on the branch
  `run/<run id>`, states the commit it was cut from as the workspace's `base`, and records the row `creating`, then
  `ready` (`failed`, with the reason and no directory, when the clone fails). It tears the checkout down on request,
  only inside its root.
- **`AshEnterprise.Execution.WorkspaceTools`** is a resource with no table whose actions (`list_files`, `read_file`,
  `edit_file`) are the targets an agent lists in its `tools`. Paths are relative to the checkout; an absolute path, `..`,
  `.git` and a symbolic link are refused. `edit_file` replaces one occurrence of `old` with `new` (an empty `old`
  creates a file) and refuses a `digest` that is no longer the file's. A refusal is an answer to the model, not a failed
  invocation. The call is made for the run named by the invocation it runs as and in that run's ready workspace.
- **The journal.** Each call writes one `AshEnterprise.Execution.ToolCall` row as it ends, as the machinery, under the
  run's correlation id; `args` and `result` are sealed under the run's erasure scope. `digest_before` and
  `digest_after` (new, `ash_agent#95`) hold the digests of the file an edit changed. They are keyed, as every digest an
  approval may rely on is: an HMAC under the scope's digest key (`AshEnterprise.Execution.DigestKey`), so a shredded
  scope cannot confirm a guess. They replace the per-call digests a harness keeps in process memory. `seq` is the
  run's next number and a clash is retried.
- **Footprint.** The only record a tool writes is the journal row, declared as `edits` on each action. The files are
  outside every record: they are read when the run completes, as the patch set
  (`AshEnterprise.Execution.RecordFilePatches`), which is where the edit set and its digest come from.
- **Migration.** Two nullable columns on `exec_agent_tool_calls`. It waits for the owner's deploy decision, as the
  patch set's migration does.
- **Not built.** No agent lists these tools yet (the role agents hold none), and nothing provisions a workspace when a
  coder child starts: a caller does, through `Workspaces.provision/2`.
