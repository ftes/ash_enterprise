# ADR 0061 — Judgment surfaces ship with ash_judgments; a host binds them to its own resources

- **Status:** accepted (2026-10-31), implemented
- **Date:** 2026-10-31

## Context

The System One loop has every record and every person-gated act, and no screen:

- bandings in the `review` band waiting on a person's verdict;
- calibration runs that propose a band table, waiting on a certification;
- the certification and the publication themselves (ADR 0041);
- the facts each admission writes, with their status and provenance.

`AshEnterprise.SystemOne.ReviewQueue` reads the pending work and says so in its moduledoc: "data surface — no UI".
In practice, every act so far has been run from a script over `:erpc`. That includes certifying and publishing the
first three standards band tables on 2026-10-31.

The records are built from `ash_judgments` fragments, so any application using the package has the same gap. Luke
asked on 2026-10-31 for surfaces that are easy to bring into this application and into the applications built from it.

Two constraints shape the answer:

1. **ADR 0005:** A2UI surfaces are standalone `AshA2ui.Standalone` modules in the web layer, never `a2ui do` blocks
   inside resources. The domain layer must not depend on `ash_a2ui`.
2. **The resources are the host's.** A host builds `Banding`, `CalibrationRun`, `HumanVerdict` and the rest from the
   package's fragments on its own base resource, with its own policies and tenancy. A surface the package ships cannot
   name them. Some reads cross two of them: "a banding with no verdict for any of its observations" is an `exists`
   over the host's verdict resource, and Ash takes the related resource of an unrelated `exists` only as a literal
   module.

## Decision

### The surfaces ship in `ash_judgments`, as macros a host binds in its web layer

`ash_judgments` takes `ash_a2ui` as an optional dependency and ships five surface macros under `AshJudgments.A2ui`.
Each one compiles only when `ash_a2ui` is loaded. A host binds a surface to its own resource in its web layer:

```elixir
defmodule MyAppWeb.A2ui.VerdictsUI do
  use AshJudgments.A2ui.Verdicts, resource: MyApp.SystemOne.Banding
end
```

The macro expands to an `AshA2ui.Standalone` module in the host. So ADR 0005 holds, and ash_a2ui's verifiers check
every field and action the surface names against the host's resource when the host compiles.

| Surface | Over | Shows | Acts |
|---|---|---|---|
| `Verdicts` | the banding resource | bandings in `review` with no verdict, oldest first: family, question, the model's answer, the reason | record a verdict (the person's value and reason) |
| `BandTables` | the calibration-run resource | proposed tables without a certification: n, the threshold at α, ECE, Brier, the model | certify and publish |
| `Certifications` | the certification resource | the certifications in force, with who certified them | revoke |
| `Calibration` | the calibration-run resource | every run per family in order: n, n per class, ECE, Brier, the threshold at the family's α, the result | none |
| `Facts` | the facts resource | current facts per subject and predicate: value, holds, status, admission grade, the admission behind it | none |

### Every act is an action on the host's resource, under the host's policies

A surface offers only actions that exist on the resource it is bound to, and names them in its allowlist. That's the
MDM steward queue's pattern (ADR 0054). The package documents the contract each surface reads and acts through: the
read's name, the action's name and its arguments.

- **Where the work is the package's own,** the package supplies the implementation as a module the host's action
  names. Recording a verdict for each observation of a banding is the example.
- **Where a read crosses two host resources,** the host declares it, naming its own resource literally. The awaiting
  read is one filter:
  `band == :review and not exists(MyApp.HumanVerdict, judgment_id in parent(observation_ids))`.
- **Where the act reaches host machinery,** the host writes the action itself. Publication is the example: a generic
  action that renders the proposal's DMN, saves the draft in the host's decisions store, records the certification as
  the person and publishes, in one transaction, so a verifier refusal leaves no certification behind. It is an action,
  not ash_a2ui's `via`: `via` swaps the action for a function at click time, so the action's own policies would not
  guard the act.

The verdict, the certification and the revocation are human-only actions (ADR 0059). Each declares its effects
(ADR 0057) as a person's confirmed act: `kind: :execute`, `open_world?: false`, `approval: :confirm`,
`intent: :approve`. An agent's request for the certification or the revocation goes through a governed invocation
that a person approves (ADR 0055; see the amendment below), never as the person; the verdict is never an agent's
(AST-136). A background job or an engine call cannot run them, and the surface runs them as the person who clicks.

### This application mounts them, and keeps the cross-kind queue and question proposals as its own

ash_enterprise binds the five surfaces under `/app/judgments/*`, lists them in the launcher in a Judgments group, and
gives each an ACP command, so an agent can open one for the person in chat: the agent points, the person clicks. Two parts stay host
surfaces, because their records are the host's own:

- **question proposals** (S1-61, `SystemOne.QuestionProposal`);
- **the cross-kind review queue,** which also counts MDM matches (ADR 0054).

The queue links each kind to the surface that settles it. Every surface keeps its `/admin` equivalent (ADR 0005).

## Amendment, 2026-10-31 — certifying and revoking are governed; the click confirms its own request

Certifying a band table and revoking a certification are governed targets (ADR 0055, S1-78), so an agent can ask
for them and a person approves; the verdict is not (AST-136).

- **The targets.** `CalibrationRun.certify_and_publish` and `BandTableCertification.revoke` declare `approval:
  :confirm` with `approver_role: :administrator`, and carry `AshAgent.Validations.Governed`. A direct call is refused
  as `Ungoverned`. (Superseded the same day by the follow-up below: the approver role is now `:judgment_certifier`.) `certify_and_publish` also names
  `preconditions: [:record_id]`; a generic action has no subject row, so what binds the approval to the run is its
  `args_digest`, and the action refuses a run that is already certified. Its refusals are
  `AshAgent.BusinessError`s with stable codes (`unpublished_draft_exists`, `already_certified`,
  `verifier_refused:<findings>`, and so on).
- **An agent's request** is `Execution.invoke` with the key `certify:<run id>` or `revoke:<certification id>`,
  from `CalibrationRun.request_certification` and `BandTableCertification.request_revocation`. The same key and
  request returns the same row; any other request under that key is an `:idempotency_conflict`. The request opens the
  approval `HumanTask` for the administrators, and once one approves, the target runs as the requesting person,
  rebuilt from their grants. An automation principal that is the executor is denied by the person-only policy, as
  AST-136 requires.
- **The person's own click** creates and approves its own invocation in one step. ADR 0055 lets the requester
  confirm in `:confirm` mode (four-eyes is the mode that excludes them), so no second person is needed; but the
  approval is still the existing `HumanTask.approve` door, decided by a person who holds the approver role, and the
  job runner's two steps (`apply_decision`, `execute`) are run inline by the same code the triggers use. The
  surfaces bind `certify_action: :certify_now` and `revoke_action: :revoke_now`, generic actions that call
  `AshEnterprise.Execution.Actions.ConfirmInvocation`. The key is per click
  (`certify:<run id>:click:<uuid>`), so a refusal the person then fixes can be tried again, and it never collides
  with an agent's `certify:<run id>`. A person who does not hold the approver role gets the request, left waiting,
  with its approval link, and nothing is certified. This means that clicking needs the approver role, where
  it needed only a read grant on the runs before (the Judgment certifier role, per the follow-up below).
- **Why not leave the click ungoverned.** ADR 0055 says a governed target has no door but `invoke`, and an ungoverned
  twin (the `assign` and `assign_governed` pattern) would leave the person-only act reachable by anything that
  passes the policy, with no record of who approved what.

### Follow-up, 2026-10-31 — a Judgment certifier role, and the certification names its approver

**The approver is a narrower role than Administrator.** `CalibrationRun.certify_and_publish` and
`BandTableCertification.revoke` now declare `approver_role: :judgment_certifier`. `Approval.role_name/1` turns that
into the role name "Judgment certifier", and approval candidacy is matched on that name, as it is for every other
approver role.

- **Seeding.** `Seeder.ensure_judgment_certifier_role/2` creates the role in a tenant and gives it read on calibration
  runs and certifications. `seed_tenant/1` runs it, so a new tenant has the role. A tenant that already exists gets it
  from `mix ash_enterprise.platform.grant_judgment_certifier` (dry run unless `--apply`), the same shape as the Data
  Steward role. The role is assigned to nobody.
- **Administrators do not hold it.** There is no implicit grant. Certifying publishes the table that bands a family
  live, so a person is given the role by name in the role admin, and an administrator who has not been given it
  gets the request, left waiting, with its approval link, like any other non-candidate. This changes the amendment
  above: the person's own click now needs this role, not Administrator.
- **Rollout.** The role must be created in each existing tenant and assigned to whoever certifies before the next
  certification is clicked there. Until then a click leaves its request waiting and certifies nothing.

**The certification names the person who approved it.** An approved agent request still executes as the person who
requested it, with that person's grants and no borrowed ones. What changes is the record. `certified_by` on the new
`BandTableCertification`, and on the row a revocation rewrites, is the email of the person who approved the invocation
(`approved_by_id`, set by `apply_decision` from the decided approval task), not of the executing person. The executor
hands the target its invocation under `context.ash_agent`; `AshEnterprise.Execution.Approver` reads the approver from
it. When the requester and the approver are the same person, which is the click, nothing changes. When there is no
invocation context or no approver on record, the executing person's email is used, as before.

### Follow-up, 2026-12-04 — the requests are `/mcp` tools, named by family and version (S1-112)

`AshEnterprise.SystemOne` exposes the two request actions as ash_ai tools, and `/mcp` serves them:
`request_band_table_certification` (`CalibrationRun.request_certification`) and `request_band_table_revocation`
(`BandTableCertification.request_revocation`). A tool is the request action and nothing else: it records the
invocation as the calling person, under the action's policies, and certifies or revokes nothing.

- **Named by what an agent knows.** `request_certification` takes `family` and, optionally, `record_id`, the run.
  Without the run it asks for the family's newest run awaiting certification. `request_revocation` takes `family` and
  `definition_version`, and asks for the certification in force at that version. `AshEnterprise.SystemOne.BandTableRequest`
  finds the record as the caller and passes only its id on, so the keys (`certify:<run id>`, `revoke:<certification
  id>`) and the target's arguments are the same as before. A family no question declares, a run that does not exist
  or calibrated another family, a family with nothing awaiting certification, and a version with no certification in
  force are each an `InvalidArgument` on that input, and record nothing.
- **Asking needs the read grant.** Each request action now also requires the read grant on its resource (the grant
  the Judgment certifier role carries), in a second policy beside the person-only one. The target reads the record as
  the requester once it is approved, so a request from someone who cannot read it could only fail after a certifier
  had approved it. A person without the grant is now refused when they ask.
- **No free-text reason.** An invocation records no reason, and an argument passed to the target would change its
  contract and the request's digest. A reason waits on the invocation recording one.

### Follow-up, 2026-12-07 — a request says why (S1-115)

The invocation now records one (`reason`, from `ash_agent`), so both request actions take an optional `reason`: free
text, in the agent's or person's own words, for the Judgment certifier who decides. `BandTableRequest` passes it to
the invocation through `RequestInvocation`'s `reason_argument`, never to the target, so the target's arguments, the
keys and every digest are unchanged, and an approval does not bind it.

- **Bounded and optional.** At most `AshAgent.Invocation.reason_max_length/0` (1,000) characters, which the tools'
  schemas publish; longer is an `InvalidArgument` on `reason` and records nothing. Empty or whitespace-only is no
  reason.
- **The first reason stays.** Asking again for the same record returns the same request, and its reason is the one it
  was first made with. The result carries `reason`, so an agent that asked again in other words sees which words its
  approver reads.
- **Read as text, never as a decision.** The approvals surface shows it in the task's detail ("Why it was asked",
  the review packet's `reason` section) as a plain field, which the A2UI renderer escapes. It confers nothing: the
  `ai` label still can neither ask nor approve, a requester's reason does not make them a candidate, and an automation
  principal's request is still refused as it is asked. A copy of production nulls it (greenmask).
- **Where it is shown.** The calibration and certifications surfaces list runs and certifications, not requests, so
  the approvals surface, where the `approval_url` lands, is where the certifier reads it.

## Does it consume ActorContext?

Yes, through the actions, and only that way. A surface reads through the host resource's read action and acts through
its actions, as the person who opened it. So the grant union and the precomputed `ActorContext` apply exactly as they do
anywhere else, and the surfaces add no second security model. ash_a2ui re-checks each action's `visible_when` and its
allowlist on every invoke. The rows a person may not read never reach the surface.

## Consequences

- An application using `ash_judgments` gets usable screens from five small modules and a handful of host actions,
  where it used to need scripts.
- The package now has a UI dependency, but an optional one. CI's "compiles without the optional dependencies" job
  keeps a host without `ash_a2ui` working.
- The contract is the cost: a host must declare the named reads and actions, and a surface that names one the host
  lacks fails the host's compile. That failure is ash_a2ui's verifier doing its job. Each contract is written in the
  surface's moduledoc.
- Publication stays host machinery. The package never touches a decisions store: it renders and records, and the
  host publishes.

## Reversal

Each surface is a module of a few lines in the host's web layer. Removing one is deleting that module and its route,
and removing all of them is deleting `lib/ash_enterprise_web/a2ui/judgments/` and the routes under `/app/judgments`.
The host actions the surfaces use are ordinary actions and can stay, because scripts and the queue use them too. In the
package, `AshJudgments.A2ui` is one directory behind an optional dependency.

## Alternatives considered

- **Host-only surfaces in ash_enterprise.** This is less work now. But every application built from the template
  would copy the surfaces, and every other host of the package would write them again.
- **Surfaces declared on the fragments.** This would make every host's domain layer depend on `ash_a2ui`, which ADR
  0005 forbids. It would also put UI metadata on records the host owns.
- **`AshA2ui.Dynamic` surfaces assembled at runtime.** These are for surfaces an agent composes. A person-gated
  review screen should be compiled and verified.
