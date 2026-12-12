# ADR 0093 — Charts and graphs are catalog components: `:chart` now, graph and process overlays later

- **Status:** accepted (2026-12-06), built in part: the chart component; graph and process overlays are not built
- **Date:** 2026-12-06
- **Related:** [ADR 0034](0034-canvas-dev-surface.md) (the canvas dev surface),
  [ADR 0038](0038-models-observe-declarations-decide.md) (models observe, declarations decide),
  [ADR 0039](0039-judgments-are-declared-questions.md) (judgments are declared questions),
  [ADR 0054](0054-mdm-stewardship-is-system-one.md) (MDM stewardship is System One),
  [ADR 0078](0078-values-explain-themselves.md) (values explain themselves),
  [ADR 0081](0081-the-ontology-view-is-derived.md) (the ontology view is derived),
  [ADR 0085](0085-the-domain-map-is-generated.md) (the domain map is generated)
- **Amendment 2026-12-12 (chart types and labels):** `:chart` has two more types, `:calibration` and `:dots`, and the
  options `rules`, `events`, `simulated` and `synthetic`. No option hides the two labels: they are drawn in every
  state of the chart and written into its title and series names. A calibration states `synthetic true` or
  `synthetic false`, or it does not compile, so "this set is real" is a claim a reviewer can read in the source. A
  bucket with a count of 0 is said to have no data, and without a bucket to draw there is no plot. Thresholds carry
  `band_source` and `band_age`, or say "not recorded". Hatching is not used in a chart. Needs `ash_a2ui` admin
  catalog 3.51.0. No surface declares either type yet; the conversions below are still to do.

## Context

No chart component exists in the catalog (`:report` renders rows only), and no rendering path exists for
probabilities — `ash_judgments` stores `:probabilities` as a map and shows ECE and Brier as scalars (S1-71), the
automated share over time is a `:report` (S1-77). The board's nearest asks are AST-175 (an actuals line with a
forecast *band* that varies along x) and PROD-15 (percentile bands). `:report` is the working precedent: a generic
action returning rows, params bound to a data path, an actor-scoped run, results written to a path the component
reads.

Engines assessed 2026-12-06: Observable Plot (ISC, SVG, marks and axes default to `currentColor`), D3 (ISC),
Cytoscape (MIT, already bundled), dagre (MIT), Mermaid (MIT, already bundled); elkjs is EPL-2.0 and excluded even
though it passes a strict CSP (ONT-49); uPlot (MIT) is canvas and cannot read shadow-DOM custom properties without
JS.

## Decision

- One `:chart` component, declared like `:report`: a generic action's rows, trimmed to `x` and `y` keys, drawn as
  `:line` or `:stacked_bar`, with an optional `band` — two numbers (a constant range on the y axis) or two row keys
  (a range per x: a forecast band, AST-175; percentiles, PROD-15). More types are additive (`:dots` for a
  distribution, `:calibration` for a reliability diagram); they are not separate components.
- A `:calibration` chart draws its rules at λ_low and λ, shows the band's age and source, and carries a mandatory
  "synthetic set" banner *outside* the chart (S1-86, CLIN-25); a probability is said in words beside its threshold
  (S1-87). A simulated series is labelled as simulated.
- The action runs actor-scoped under the surface's `authorize?`; the chart reads only what the action returned and
  marks nothing. The chart's rows are also drawn as a visually hidden, captioned `<table>` in the DOM for
  assistive technology (the `:report` renders a list, not a table — the chart element builds the table itself).
- Engine: Observable Plot (ISC), SVG, inheriting `currentColor`, series colours resolved from the catalog's tokens
  and re-resolved when the theme changes — the canvas graph's method. Loaded on first use, like Mermaid and pdf.js.
- Graphs stay on what exists: Cytoscape (MIT) with containment-first layout and the accessible tree (ADR 0034),
  the matrix past 45 edges (ADR 0085); processes on Mermaid `liveDiagram` with located markers. A `graph` component
  for the canvas is the next increment, and it takes what the tickets ask for: each node cites an atom id or a
  version hash (AEG-39, AEG-91, AEG-112); declared and observed edges are marked apart; the unresolved group is
  drawn, never hidden (ONT-128, AEG-52, AEG-54); labels carry no data values; hidden types are absent from the
  payload and the text (ONT-119, ONT-141, AEG-50). Weights, tones and an as-of scrub on `liveDiagram` follow.
  elkjs (EPL-2.0) is excluded although it passes a strict CSP (ONT-49); bpmn-js and dmn-js stay under the bpmn.io
  licence with its watermark.
- The first conversions after the deployment's pulse: calibration surfaces that show ECE and Brier as scalars
  (S1-71, AEG-67, AEG-76) and the automated-share report (S1-77).

## Does it consume ActorContext?

No new consumption; every read stays under the surface's policies, and the chart draws only what its action
returned to the actor.

## Consequences

A chart is one declaration on a surface, with the data table free for assistive technology. Probability curves,
forecast bands and percentile bands have one home and one licence story (ISC engine, MIT/Cytoscape and Mermaid for
graphs). The catalogue gains one more component family whose verifier rules run at compile time. New chart types
are additive DSL, not new components — no second vocabulary. The engine is a build-time dependency of the host's
assets bundle and loads lazily, so surfaces without charts pay nothing.

## Reversal

Remove the `:chart` kind and its element; surfaces fall back to `:report` tables, which is what they render today
anyway. The `graph` increment is optional to every existing surface: Cytoscape and Mermaid rendering stays as is.
