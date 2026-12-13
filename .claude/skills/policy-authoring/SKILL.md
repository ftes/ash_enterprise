---
name: policy-authoring
description: "Use when writing, debugging or reviewing Ash policies and authorization checks in this application. Covers the additive grant model, the forbid_if prohibition, and the rule that policy checks never query."
---

# Writing policies

Read `docs/manifesto/03-authorization-is-data.md` first. This skill is the
operational summary; that document is the argument.

## The model in one line

**Access is a pure union of grants. There are no deny rules.**

A principal may act on a record if **any** of four paths grants it, and the
paths never subtract:

1. **Role grant** — `(role, privilege, depth)` from `RolePrivilege`, unioned over
   direct roles and roles inherited through owner-team membership.
2. **Share** — an explicit `AccessGrant` row for the actor or one of their teams.
3. **Hierarchy** — manager or position chain, if enabled (off by default).
4. **Self-service** — an action the resource declares `self_service:`, which any
   active member may run on their own behalf with no grant: a generic action
   outright, a create or read only on rows they own (ADR 0052). Updates and
   destroys cannot be declared.

This comes straight from Dataverse: *"all privilege grants are accumulative with
the greatest amount of access prevailing."*

## The two hard rules

### 1. Never use `forbid_if` for row access

A single `forbid_if` breaks additivity and reintroduces order-dependence. Once
one exists, no grant can be reasoned about in isolation and every new rule
potentially interacts with every existing one.

`forbid_if` is legitimate **only** for concerns that are not row access at all —
a globally disabled account, a decommissioned tenant — and those belong in a
bypass or a plug, not in the per-record union.

```elixir
# Correct: each clause is one grant path; any one succeeding is sufficient.
policy always() do
  authorize_if AshPlatform.Security.Checks.RoleGrant
  authorize_if AshPlatform.Security.Checks.SharedWithActor
  authorize_if AshPlatform.Security.Checks.HierarchyGrant
  authorize_if AshPlatform.Security.Checks.SelfService
end
```

### 2. A policy check must never query

Everything a check needs — team ids, business-unit subtree, privilege map,
reporting chain — is precomputed **once per request** into
`AshEnterprise.Security.ActorContext` by `AshEnterpriseWeb.Plugs.LoadActorContext`.

Checks read precomputed sets and do set membership. **A check that issues a query
is a bug, not a slow path** — policy checks run on every read of every resource,
so a query there multiplies with rows returned.

If a check needs something the context does not have, add it to the context.

## What a grant does not check: the ids written into a row

A grant says who may write a row, and the tenant boundary whose row it is. Neither looks at the ids the write
puts in it. `AshEnterprise.Platform.Changes.OwnTenantReferences` does, on every create and update of every
platform resource: a person may refer only to rows of their own tenant, and another tenant's id is refused in the
same words as an id that is nobody's ("does not exist"). It is a change, so it may query.

- A `belongs_to`, an owning column, an owner or a principal is checked with nothing to declare. An id kept any
  other way is added to `AshEnterprise.Platform.TenantReferences`, or given a reason in
  `test/ash_enterprise/security/tenant_references_test.exs`, which fails until one is done.
- A validation that looks at the row a caller named asks `OwnTenantReferences.refers_within_tenant?/3` first.
  Otherwise its own message says something about another tenant's row.
- Never read a row by a caller's id with `authorize?: false` and no tenant.
- A person in no business unit is in no tenant. Only the platform operator finds, changes or places them
  (`AshEnterprise.Security.Checks.UnplacedPeople`).

## Bypasses that stop short: `human_only` and `machinery_only`

Three bypasses precede the union (the two engines and `SystemActor`), and a
bypass covers everything after it. To keep an action for a person alone,
declare it `human_only:` on the base resource; to keep it for the job runner
alone, declare it `machinery_only:` (ADR 0059).

| Declared | Engine bypasses | `SystemActor` bypass | Union |
|---|---|---|---|
| `human_only` | no | no | yes; a system actor gets nothing |
| `machinery_only` | no | `oban` only | does not apply |
| `engine_only` | yes | no | does not apply |

`engine_only:` is for rows the engines write as their own record, which other
code then trusts: a recipe's `Dispatch` and an `Instance`'s parent (ADR 0069).

Both narrow a path; neither denies. Never reach for `forbid_if` or
`policies?: false` to make an action person-only.

## Filter checks, not simple checks

Prefer `Ash.Policy.FilterCheck` for anything record-dependent, so **reads narrow
rather than raise**. A user listing records gets the subset they can see, not a
403.

This is better security as well as better behaviour: a forbidden error confirms
that a record exists. Ash applies the same filter as a predicate for writes, so
one implementation covers all four action types.

`Ash.Policy.SimpleCheck` is right only when the answer does not depend on the
record — `SystemActor` is the example.

## Depth semantics

| Depth | Reaches |
|---|---|
| `:global` | everything in the tenant |
| `:deep` | the scoping business unit **and everything beneath it** |
| `:local` | the scoping business unit only — **not** its children |
| `:basic` | records the actor owns, or one of their teams owns |

Depth is a **total order**: `global ⊃ deep ⊃ local ⊃ basic`. `:local` and `:deep`
are collapsed into a single id set at context-build time, so by the time a check
runs there is no hierarchy to walk.

A grant at a depth the resource's ownership model cannot support is **rejected at
assignment time** — `:basic` on an organization-owned resource reaches zero
records while reading in the UI as a restriction.

## Debugging

```elixir
# In config/dev.exs -- already set
config :ash, :policies, show_policy_breakdowns?: true

# Pre-flight a decision without performing it
Ash.can?({Resource, :read}, actor, tenant: tenant)
Ash.can?({record, :update}, actor, tenant: tenant)
```

The policy flowchart at `/clarity` renders the actual evaluation order, labelled
with each check's `describe/1` output. If a check's description is vague, fix it —
it is what someone reads off the diagram.

## Testing

`test/ash_enterprise/security/conformance_test.exs` is the truth table and the
first thing to read when the model surprises you. Add cases there rather than
testing authorization incidentally inside feature tests.

Phrase each test as the thing that must **not** happen. Every way to get
authorization wrong makes it more permissive, and none of them raise.
