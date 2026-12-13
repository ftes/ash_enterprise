# ADR 0094 — Generative UI stays catalog-bound

- **Status:** accepted, not built (2026-12-06)
- **Date:** 2026-12-06
- **Related:** [ADR 0033](0033-experience-layer-adoption.md) (the experience layer),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (consequential acts are governed invocations),
  [ADR 0057](0057-actions-declare-their-effects.md) (actions declare their effects),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement)
- **Amendment 2026-12-13 (layouts, sources, recipes):** this replaces the second point of the decision. A spec may
  have a `layout` (with rows), a `document_pane`, and the components `chart`, `report`, `tree`, `graph`, `diff`,
  `log_tail`, `tape` and `receipt`. What such a component reads is a name the host offers (`sources:`). A spec never
  names a module or an action. Whether rows are simulated or synthetic is part of the host's offer: a spec cannot say
  it, or name a world. Every key is drawn, or refused by its path, and a spec is bounded in size. A host may offer
  recipes (`config :ash_a2ui, :recipes`), arrangements a person wrote, which a spec names with its bindings; what a
  recipe makes goes through the same verifiers. The ladder is the JSON Schema, then `resolve/2`, then a judge the host
  configures (`config :ash_a2ui, :judge`); a missing or failing judge is "not judged", never a pass. This application
  offers no source, no recipe and no judge yet, so a composed spec can have a layout and none of those components.
  Needs `ash_a2ui` admin catalog 3.58.0.

## Context

An LLM that composes interfaces from raw parts produces interfaces nobody vetted. The Portal UX Agent's finding is
that a constrained plan plus a deterministic renderer works: the LLM plans, the renderer assembles from a vetted
component set. AUI-Gym evaluates generated UI by task solvability, not beauty. A2UI v1.0 makes the catalog the
constraint and removed theme from the wire; MCP Apps proposes a `hostContext` so the renderer — not the wire —
owns adaptation; ACP v1 defines no UI representation at all, so surfaces ride in `_meta`. This host already has
the machinery: `AshA2ui.Dynamic` takes a schema-bound plan and the compile-time verifiers check it at runtime.

## Decision

- `AshA2ui.Dynamic` stays the single generative path: a schema-bound plan that the compile-time verifiers check at
  runtime, drawn by the deterministic renderer. No raw A2UI, no HTML, no iframe UI (MCP Apps and the Apps SDK
  would add a second rendering stack).
- `layout` and `:chart` are not in the dynamic vocabulary yet; they join when a second composed use exists, under
  the same verifiers.
- The renderer owns adaptation. A host-context block — container class, density, locale — may be added to
  capability negotiation, modelled on MCP Apps' `hostContext`; theme never returns to the wire.
- Evaluation ladder for any generated surface: schema validity, then executability (AUI-Gym's measure), then a
  judge.
- ACP is unchanged: a work surface is one composed surface, carried as `_meta.a2ui`; no ACP field is added. Two
  upstream fixes are noted for `ash_acp`: the `_ash/` prefix where ACP recommends reverse-DNS, and `ash_ext.json`
  saying "A2UI v0.9.1" against 1.0 elsewhere.

## Does it consume ActorContext?

No. Every action an agent or a client raises runs as the actor through Ash, as ADR 0055 already requires.

## Consequences

Every interface a model influences is checkable by the same verifiers that check declared surfaces; nothing can
reach the DOM that the catalog cannot draw. The cost is expressiveness: a generated surface cannot do what the
catalog has no component for, and the fix is upstream (a new catalog component under ADR 0070's ladder), not an
escape hatch. Generated surfaces inherit the table contract (ADR 0095) and the layout entity (ADR 0091) when they
join the vocabulary, so generative and declared UI converge on one interaction model instead of drifting.

## Reversal

Adopting raw-A2UI or HTML rendering later means adding a second renderer beside `AshA2ui.Dynamic` and an
authorization story for arbitrary markup — the reversal statement is that this ADR's rejection of a second stack
is what would change, and the catalog seams (ADR 0090) remain the contract either way.
