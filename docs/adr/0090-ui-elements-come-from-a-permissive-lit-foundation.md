# ADR 0090 — UI elements come from a permissive Lit foundation; concepts are borrowed

- **Status:** accepted, not built (2026-12-06)
- **Date:** 2026-12-06
- **Related:** [ADR 0005](0005-admin-and-a2ui-division-of-labour.md) (ash_admin and ash_a2ui: division of labour),
  [ADR 0033](0033-experience-layer-adoption.md) (the experience layer),
  [ADR 0050](0050-neobrutalism-design-system.md) (the design system),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  and ash_a2ui ADR 0001 (the catalog's stable seams)

## Context

OpenBridge's licence (AGPL-3.0 for 180 days per release, then Apache-2.0; release 2.1.1 of 2026-11-12 turns
Apache-2.0 on 2027-05-11) makes adopting its web components now a licence obligation we do not want. Its design
concepts — alerts as state, advice beside setpoints, the integration system, token naming — are documented under an
Apache-2.0 guideline and are borrowable as ideas.

The hard gates for an element foundation: permissive licence; no second `lit` beside `lit 3.3.3` (a second copy
breaks single-element registration and doubles bundle size); themeable by CSS custom properties only (the token
sheet crosses shadow DOM); dense grids possible (every work surface starts from a table); actively maintained.
Thirteen candidates were assessed on 2026-12-06 against these gates
([docs/research/ui-foundations-assessment.md](../research/ui-foundations-assessment.md)): Vaadin core (Apache-2.0,
imports `lit ^3.0.0`, `vaadin-grid`, Lumo compact) passes every gate; IBM Carbon web components passes but runs
`ibmtelemetry` on postinstall; SAP UI5 passes the licence but carries a second `lit-html`; Spectrum 2 fails the grid
gate; iX, Web Awesome, Lion, PatternFly, Fluent, Material Web, Clarity, lightning-base-components fail on grid,
completeness, maintenance or licence.

## Decision

- The token sheet stays the single source of look (`assets/css/neobrutalism.css`, the `--a2ui-*` and
  `--ash-admin-*` bridges). Layout is separated from branding, as A2UI v1.0 does on the wire.
- Elements for generated surfaces come from one permissive Lit foundation, bound through the catalog's stable seams
  (swaps and `deps.renderActionButton`, ash_a2ui ADR 0001 §6). Default: Vaadin core. The probe
  (`scripts/research/foundation_probe.mjs`) can only overturn it: a candidate with strictly more passed checks wins;
  if none passes checks 1–4, no external base is adopted. **Probe runs 2026-12-06 (harness incomplete:
  theme and axe checks unverified for every candidate) and 2026-12-08 (harness completed: upgrade
  waits, shadow-piercing reads, per-vendor label mechanisms, registered-property-aware token sets).
  The 12-08 run's verdict, each candidate failing exactly one check:** Vaadin core — theme ✓,
  axe ✓, gzip 124 860 B, but a text field that carries a visible label measures 56 px (the label
  rides on the control; the control alone is 32 px); IBM Carbon — tags/compact/axe ✓ at 263 463 B,
  but **not themeable by CSS custom properties**: its compiled literals ignore `--cds-button-primary`
  even set on every element of the control (theming means its theme classes or an SCSS recompile);
  SAP UI5 — theme/compact ✓ at 270 301 B, but an emphasized button whose background a host
  re-colours fails contrast 1.13:1 (its label text is the brand blue `#0064d9`, and neither
  `--sapButton_Emphasized_TextColor` nor `--sapContent_ContrastTextColor` reaches the text).
  **By the rule, no candidate passes checks 1–4: no external base is adopted now and the stock
  catalog stays.** Re-run when any candidate fixes its failing check (or OpenBridge at 2027-05-11);
  the recorded numbers live in `docs/research/ui-foundations-assessment.md` §7.
- No HEEx component kit is added. Mishka Chelekom and Phia UI fail the gates; Petal Components is the recorded
  fallback.
- OpenBridge's code is not adopted before 2027-05-11, when 2.1.1 becomes Apache-2.0; its concepts are adopted in
  ADR 0091 and ADR 0092. Re-run the probe for OpenBridge at that date.
- Element swaps are not part of this decision; they follow as their own changes, one seam at a time.

## Does it consume ActorContext?

No. The element base renders what the catalog hands it; authorization stays in Ash.

## Consequences

Every generated surface keeps its look from one token sheet while its elements can move between foundations.
The catalog's stable seams are the only contract to preserve across swaps. A second `lit` is ruled out by gate, so
candidates that ship one (UI5's `lit-html`, Clarity's `lit ^2.1.3`) are structurally excluded until they drop it.
The probe script stays so the decision can be re-run — for OpenBridge on 2027-05-11, or when a candidate's
maintenance state changes.

## Reversal

The decision is re-made by running the probe and recording a different winner in this file and in
`docs/research/ui-foundations-assessment.md` §0 and §7. A host that adopted Vaadin elements through the catalog's
seams swaps them by replacing the element definitions behind those seams; no surface declaration changes.
