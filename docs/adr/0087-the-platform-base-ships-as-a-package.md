# ADR 0087 — The platform base ships as a package

- **Status:** accepted, not built (2026-12-03)
- **Date:** 2026-12-03
- **Related:** [ADR 0003](0003-attribute-multitenancy.md) (tenancy and the business-unit hierarchy),
  [ADR 0043](0043-automation-authority-is-a-grant.md) (automation authority is a grant),
  [ADR 0052](0052-self-service-actions.md) (self-service actions),
  [ADR 0056](0056-the-ash-agent-package.md) (a package the host instantiates),
  [ADR 0059](0059-version-number-is-an-optimistic-lock.md) (human-only and machinery-only actions),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement)

## Context

Every resource here uses `AshEnterprise.Platform.Resource`. Ownership, provenance, the lifecycle, the optimistic lock,
tenancy, audit, soft delete and the grant union come from it, and the checks that authorize every call read an actor
context computed once per request. None of that is about this application's domain. It is the base the manifesto
argues for, and it is true of any Ash application that wants the same guarantees.

Today it lives only here. A host that wants the base and cannot fork this application has no way to depend on it: it
has to copy it, and a copy drifts. ADR 0070 puts code at the highest layer where it is true. For the base, that
layer is a package.

What stands in the way, verified at this repository's main on 2026-12-03:

- **The base names this application's modules.** `Platform.Resource` writes its audit events to
  `AshEnterprise.Audit.EventLog`, stamps every event with `AshEnterprise.Platform.Changes.StampCorrelation`, sends
  lineage through `AshEnterprise.Lineage.Transport` and adds the engine bypasses for `ash_bpmn` and `ash_decisions`
  by name.
- **The actor context reads this application's resources by name**: the business units, team memberships, role rows,
  role privileges, access grants and automation roles. It also folds in two concerns that are this application's
  own, the task candidacy sets and the feature-flag set.
- **The system actors are one module's list of functions**, and the checks match the module's struct.
- **The owner-only and hierarchy settings are lists and config this application keeps** under its own app name.

The packages that already ship with a host-declares shape (`ash_agent`, `ash_signatures`, `ash_mdm`) show the
pattern: the package ships the machinery, and the host declares the concrete resources with its own tables, domains,
data layer and policies.

## Decision

**The generic platform base moves into a public MIT package, `ash_platform`, and this application adopts it.**

1. **The package holds the machinery, not the resources.** It ships the base builder (`AshPlatform.Resource`), the
   `platform` section and its transformers and verifiers, the lifecycle, the system-actor catalogue, attribution of
   work done on someone's behalf, the grant union's policy set and checks, the actor context machinery, hierarchy
   security and the audit redaction change. It ships no table and no concrete resource.

2. **A registry becomes a declaration the host makes.** Where the base named this application's modules, the host now
   names them once:
   - its base: `use AshPlatform.Resource` with the event log, the changes stamped onto every audit event, the
     extensions every resource carries, the lineage transport and the engine checks;
   - its system actors: `use AshPlatform.SystemActor` with the names, the one machinery actor and the unprivileged
     attribution labels;
   - its actor context: `use AshPlatform.Security.ActorContext` naming its role, grant, team and business-unit
     resources, its owner-only predicate, its hierarchy config and its own extra fields, filled by `extend/3`, and
     `config :ash_platform, actor_context:` so a check can build a context for an actor that arrives without one.

3. **The host keeps its tables.** Every concrete resource stays in this application under the name, table and domain
   it has now. Adopting the package changes module names in the platform layer and moves no table:
   `mix ash.codegen --check` reports no migration. That is the acceptance test.

4. **The rename is one change, with no aliases left behind.** `AshEnterprise.Platform.*` and
   `AshEnterprise.Security.*` modules that move become `AshPlatform.*` in the same change that adopts the package, and
   every caller is updated in it. The modules that stay (the concrete resources, the correlation id, the seeder and the
   privilege registry, the sign-in doors and the directory sync) keep their names.

5. **What stays here, for now.** The generic parts of sign-in and directory sync and the privilege synchronisation are
   not in the first cut. Each is a candidate for the package once a second host needs it (ADR 0070's rule of two), and
   each will move with its own decision.

6. **The package depends on nothing a host may not use.** It depends on `ash` and `spark`. The extensions the base adds
   when a resource turns them on (`ash_postgres`, `ash_events`, `ash_archival`, `ash_state_machine`, `ash_json_api`,
   `ash_graphql`) are the host's dependencies.

## Consequences

- A host gets the base by depending on a package and writing three declarations, instead of copying this
  application.
- A fix to the base is made once, in the package, and every host takes it with a pin bump.
- The package's tests carry the base's own guarantees on an in-memory host: the attributes, the narrowed-action
  verifiers, the grant union end to end, the tenant boundary and the automation intersection. This application's tests
  keep proving its own resources and its wiring, and the battery proves the seam.
- This application pins the package by commit until it is published (`docs/BLEEDING-EDGE.md`), and a change to the
  base is now a package change followed by a pin bump.
- A context field this application adds (task candidacy, feature flags) is declared in its `use` and filled by its
  `extend/3`; the package never learns about it.

## Amendment (2026-12-04): the grant machinery follows the base

Point 5 left the privilege synchronisation here until a second host needed it. A host that takes the base as a
dependency needs it at once: without the privileged-role reads, the operator-only refusal, the grant's audit stamp
and the boot-time sync, it has the checks but not the machinery that keeps grants safe to hand out. These move to
the package in the same host-declares shape:

- the privilege resource implements `AshPlatform.Security.PrivilegeCatalogue` (which resources are operator-only,
  which pairs are privileged);
- `AshEnterprise.Security.PrivilegedRoles` is `use AshPlatform.Security.PrivilegedRoles`, naming the actor context,
  the privilege resource and the role resource;
- the role privilege grant uses `AshPlatform.Security.Changes.StampPrivilegeGrant` and
  `AshPlatform.Security.Validations.OperatorPrivilegeNeedsSystemActor`;
- `AshEnterprise.Platform.PrivilegeSync` is `use AshPlatform.PrivilegeSync`, with the seeder behind its three
  callbacks.

The privilege catalogue's derivation follows: one privilege per verb per resource and one per secured column, with
the depths each ownership model reaches, is `AshPlatform.Security.PrivilegeCatalogue.desired_privileges/2` over the
resources this application names (`Seeder.platform_resources/0`: its domains' resources on the base, plus the ones it
governs besides).

What each list holds (the operator-only and owner-only resources, the authority domains, the governed resources) and
which roles are widened at boot stay this application's decisions. No table moves.

## Reversal

Copy the package's `lib/` back under `lib/ash_enterprise/platform/` and `lib/ash_enterprise/security/`, rename the
modules back, fold the host declarations into the copied modules and drop the dependency. It is a mechanical change of
a few hundred files, with no migration either way, because no table moved.
