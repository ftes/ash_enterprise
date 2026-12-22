# UI foundations — assessment

*Assessed 2026-12-06 via 29 read-only scout passes (three workflowz pools) and one plan critique over primary sources — package manifests, licences, docs, arXiv — and this repository; re-checked against origin/main 3cce846f and the Plane board the same day. Every fact carries its check date.*

## 0. Verdict

Six decisions, argued in ADR 0090–0095:

1. **Element base (ADR 0090):** Vaadin core by default, selected by probe; a candidate with strictly more passed checks wins. No HEEx kit; Petal is the fallback.
2. **Work surfaces (ADR 0091):** a `layout` entity declares two or three columns of existing components; five archetypes are compositions; selection stays in the address; layout state follows the container.
3. **Attention and advice (ADR 0092):** alerts are stateful records, not toasts; advice is never a button; one flash tempo; blocking conditions never toast.
4. **Charts (ADR 0093):** a generic action's rows drawn as `:line` or `:stacked_bar`, optional band; Observable Plot as engine; graphs stay on Cytoscape and Mermaid.
5. **Generative UI (ADR 0094):** `AshA2ui.Dynamic` stays the single path; no raw A2UI, HTML or iframe UI.
6. **Tables (ADR 0095):** one interaction contract in the catalog's `dataGrid` reaches every table on every host.

Probe result (§7): re-run completed 2026-12-08 with the harness finished — every candidate fails exactly one check (Vaadin: a labelled text field measures 56 px in compact mode; Carbon: not themeable by CSS custom properties, compiled literals; UI5: emphasized-button contrast 1.13:1 under a re-coloured background), so by the decision rule no external base is adopted and the stock catalog stands (ADR 0090).

## 1. Component foundations against the hard gates

Gates: permissive licence; no second `lit` beside `lit 3.3.3`; themeable by CSS custom properties only; dense grids possible; actively maintained.

| Candidate | Licence | Lit | Grid | Density | Theming | a11y | Latest | Verdict |
|---|---|---|---|---|---|---|---|---|
| **Vaadin core** (`@vaadin/*`) | Apache-2.0 | `lit ^3.0.0`, imported | `vaadin-grid` | Lumo compact preset; `--vaadin-input-field-height` | base styles, no design language; Lumo/Aura | "WCAG 2.1 level AA", TetraLogical yearly | v25.3.8, 2026-12-03 | **passes every gate** |
| **IBM Carbon** web components | Apache-2.0 | `lit ^3.1.0`, external in `es/` | `cds-table` (DOM table) | 2x grid; rows xs 24 – xl 64 px | `--cds-*` from DTCG tokens; 4 themes | WCAG 2.1 AA, tested | v11.122.0, 2026-12-02 | passes; `postinstall` runs `ibmtelemetry` |
| **SAP UI5 Web Components** (+ `-fiori`) | Apache-2.0 | own framework; `lit-html ^2.0.1` | `ui5-table` | Cozy / Compact | `--sap*`; `sap_horizon` | WCAG 2.2 / ARIA 1.2, tested | v2.29.0, 2026-11-18 | licence passes; second `lit-html` is a risk; ships `FlexibleColumnLayout`, `ShellBar`, `SideNavigation` |
| Adobe Spectrum Web Components | Apache-2.0 | Lit `^3.1.3` | table, not grid; no date picker | size s–xl | `--swc-*` | axe in repo | 1.12.6, 2026-11-10 | fails grid |
| Siemens Industrial Experience (iX) | MIT (brand theme restricted) | Stencil, no lit | none (AG Grid theme) | `data-ix-density="compact"` | `--si-sys-color-*` | "strive for WCAG AA" | 6.0.0, 2026-11-24 | pattern and token reference |
| Web Awesome (Shoelace archived 2026-05-14) | MIT | `lit ^3.2.1` | grid, combobox, date are Pro | size attributes | `--wa-*` | UNVERIFIED | 3.15.0, 2026-11-17 | incomplete in the free tier |
| ING Lion | MIT | `lit ^3.3.3` | none | none | JS subclassing, no tokens | WCAG 2.2 AA aim | 0.28.0, 2026-12-03 | behaviour layer only |
| PatternFly Elements | MIT | `lit ^3.3.2` | basic table | compact modifier | `--pf-v5-*` | strong | 5.0.0, 2026-05-03 | incomplete |
| Fluent UI Web Components v3 | MIT | FAST Element | none | UNVERIFIED | flat tokens | UNVERIFIED | 3.2.5 | fails grid |
| Material Web | Apache-2.0 | Lit peer | none | — | `--md-*` | claimed | v2.5.0, 2026-07-14 | maintenance mode |
| VMware Clarity Core | MIT | `lit ^2.1.3` (second lit) | `cds-grid` | compact | `--cds-global-*` | strong | 6.17.0, 2026-02-02 | discontinued |
| Salesforce lightning-base-components | MIT | LWC + synthetic shadow | datatable | comfy/compact | SLDS | claimed | alpha, deprecated | fails |
| OpenBridge | AGPL-3.0 for 180 days per release, then Apache-2.0 | `lit ^3.3.3` | basic table | 48 px touch targets | CSS variables, 4 palettes | contrast deliberately untested | 2.1.1, 2026-11-12 → Apache 2027-05-11 | concepts only |

Chart and graph engines: Observable Plot (ISC; SVG; "marks and axes default to currentColor"), D3 (ISC), Cytoscape (MIT, bundled), dagre (MIT), Mermaid (MIT, bundled); elkjs is EPL-2.0, excluded; uPlot (MIT) is canvas and cannot read shadow-DOM custom properties. Sources: §Sources.

## 2. LiveView component kits

| Kit | Licence | What it is | Verdict |
|---|---|---|---|
| [Mishka Chelekom](https://mishka.tools/chelekom) | Apache-2.0 | dev-only Igniter generator; copies HEEx + Tailwind into the host; no data grid; some components `accessible: false` | declined: light-DOM Tailwind only, nothing reaches a Lit catalog |
| [Phia UI](https://github.com/charlenopires/PhiaUI) | MIT | ejected HEEx + Tailwind kit, "829 components" | declined: no release after 2026-03-20, one author |
| Petal Components | MIT | 213 HEEx kit components, `--pc-*` custom properties | passes the gates in this assessment; the recorded fallback |
| Doggo | MIT | headless HEEx, no CSS, strong a11y diagnostics | reference for a11y diagnostics |
| Backpex, SaladUI, Kaffy, Surface, Phoenix Storybook | MIT / Apache-2.0 | admin frameworks and kits | not for this host |

## 3. Concepts to borrow, by source

Links for every source are in §Sources.

- **OpenBridge** (design guideline Apache-2.0; code not until 2027-05-11): alerts as operational *state*, not toasts — the unacknowledged / acknowledged / shelved / blocked / rectified states, "rectified but unacknowledged", five list modes (`unacked`, `all`, `shelved`, `blocked`, `rectified`), sort by severity then active then unacknowledged then newest, counter badges taking the worst open severity, one flash tempo table (fast 400/400, slow 1200/400, very slow 2800/400 ms); advice beside a setpoint, never a command; one navigation and one context selector across apps; shell patterns (top bar, brilliance menu, exclusive popovers) and `--{variant}-{state}-background-color` token naming.
- **SAP Fiori / Horizon** (guidelines unlicensed: concepts only): Flexible Column Layout — columns "can never have equal width … One of the pages is always larger (expanded)"; one column below 600 px, two to 1023 px, three from 1024 px; floorplans (list report, worklist, object page, wizard); worklist — hide, never disable, an unusable action; list report — sticky toolbar and column headers, focus on the first row; empty states — one-line reason, no primary button.
- **DeepSeek Harness (`dsh`)** (MIT, developer preview): `ui-layout` — a three-column frame where "the right column concedes space before the center", protecting 400 px for it; `ui-dockkit` — `applyOp(state, op)` returns the next state *and its undo*, `replay(initial, ops)` reproduces it, re-layout on settled gestures only.
- **Palantir Blueprint** (Apache-2.0, React): dense workbench prior art — table regions, `PanelStack`, context menus over selections, hotkeys. **Spectrum 2**: attention hierarchy — one high-attention element per page; colour for high-action moments; density as one token step. **Linear**: density by alignment and contrast discipline, not chrome; the inverted-L shell. **IBM Carbon**: one design language to two renderers from one token source; five row sizes with header and pager locked; density custom properties crossing shadow DOM. **Siemens iX**: skip links; a header slot for the top-level data context; "blocking alerts go to modal or message bar, never a toast"; grid rules — checkbox selection independent of row click, row click opens detail, actions in context menu.
- **Generative UI**: Portal UX Agent (an LLM plans, a deterministic renderer assembles from a vetted set); AUI-Gym (generated UI judged by task solvability); A2UI v1.0 (catalog is the constraint; theme off the wire; no device field); MCP Apps (`hostContext`: platform, capabilities, container dimensions, display mode, CSS variables). **ACP** (v1): no UI representation; UI rides in `_meta`; `ash_acp` already carries surfaces as `_meta.a2ui` (`deps/ash_acp/lib/ash_acp/server.ex:864-874,1459`).
- **This host and board**: a person's verdict is the steward's — an assistant may only *ask* (ADR 0055); hidden types absent from payload and text, never greyed out (ONT-119, ONT-173); two review lenses — disclosure, and unknown never shown as allowed (ONT-132); the unresolved bucket drawn, never hidden (ONT-128, AEG-52, AEG-54); "why can't I" reads `ActorContext` only (ONT-120); flags gate surfaces, never authorize (ONT-44); artifacts carry digests and CI `--check`s (ONT-27, ONT-117, JRN-21); acceptance evidence is a first-attempt pass from a clean tree (AEG-47, JRN-21); a reliability diagram needs λ_low and λ as rules and a "synthetic set" banner outside the chart (S1-86, CLIN-25).

## 4. What exists here and what is missing

- **The arrangement gap.** All three panes of a review surface are declarable today — `context` + `select_context` + `:detail` (`deps/ash_a2ui/lib/ash_a2ui.ex:2915`), related tables with `context_filter` / `require_context`, `row_actions` with `visible_when` and `prompt_fields`, deep links `?ctx[<context>]=<id>`. Not declarable: placing them side by side. The surface's entities are `context, query, diagram, page_header, section_nav, document_pane, save_bar, component, field, action`; context pickers render top of page; the only side-by-side precedent is `documentPane`. Each family builds its root id in its own builder; `AshA2ui.Manifest.for_surface` walks only `view.tables` — a layout's columns and the row's "More actions" button need anchors there (JRN-44, JRN-75, JRN-89).
- **`:report` is the precedent for `:chart`.** A generic action returning `{:array, :map}`; params render as TextFields bound to `/report/<name>/params/<param>`; the Run button dispatches the `"report"` client action; the action runs actor-scoped with the surface's `authorize?`; results land at `/report/<name>/rows`; `field` overrides label a param, a row key or the component (`deps/ash_a2ui/usage-rules/reports.md`). The host's `:pulse` report (`lib/ash_enterprise_web/a2ui/daily_ui.ex`) is the natural first chart. No Plane ticket specifies a chart; the nearest asks are AST-175 (a forecast *band* varying along x) and PROD-15 (percentile bands) — why `band` takes two row keys as well as two numbers.
- **The closest surface.** `AshEnterpriseWeb.A2ui.MdmStewardUI` (`/app/mdm`, key `:mdm`): a table with `select_context :candidate`, three person-gated row actions (`confirm`, `reject`, `escalate`), one bulk action, one flat detail. No surface is a true three-pane.
- **Visualization inventory.** Rendered today: BPMN/DMN by `bpmn-js`/`dmn-js` (watermark licence), canvas graph by Cytoscape, diagrams by Mermaid (theme observer at `deps/ash_a2ui/priv/js/ash_canvas_graph.js`). No chart component (`:report` renders rows only) and no path for probabilities (S1-71, S1-77), Rete graphs, lineage, MDM mapping graphs or provenance steps. The ontology overlay (ADR 0081) is proposed, not built.
- **End-to-end toolchain.** Browser tier: `test/e2e/surfaces_test.exs` generates one test per adopted surface through `test/support/e2e/surfaces.ex`; row actions found by accessible name through shadow roots (`ash_browser_tests`); the Ledger raises `{:undocumented_surface, …}` / `{:undocumented_action, …}` when no journey walks an adopted surface or action; `AshEnterprise.Mdm.TestSupport.staged_candidate!/4` seeds a review-banded candidate. Journeys: world `@kinds`/`@fixtures` in `journeys/world.ex`; purposes `:docs` (default), `:acceptance`, `:regression`; the lock pins 1280×800; approval is `mix ash_journeys.approve` after `impact`. **`ash_acceptance` is adopted**: item `OFF-1` in `lib/ash_enterprise/acceptance/offboarding.ex`, locked, exported to `.sdlc/acceptance/OFF-1.yaml`; `plan --check` fails `unreachable` and `partial`.
- **Conventions.** No shared roving-tabindex helper exists in the catalog: the logic is inline in `NbTab` (`deps/ash_a2ui/priv/js/nb_components.js`).

## 5. Generative UI, ACP and the harness work

The Portal UX Agent splits planning from rendering: the LLM produces a constrained plan, a deterministic renderer assembles the interface from a vetted component set; AUI-Gym judges generated UI by task solvability. A2UI v1.0 makes the catalog the constraint and removes theme from the wire, but defines no device or viewport field — adaptation belongs to the renderer. MCP Apps proposes a `hostContext` to carry the host's context to the app; ACP v1 defines no UI representation (surfaces ride in `_meta`). The DeepSeek harness's `ui-dockkit` is a deterministic docking engine — layout as a replayable op log — and its `ui-layout` a responsive three-column frame; neither is model-driven. All of this supports ADR 0094: the catalog stays the constraint and the renderer owns adaptation.

## 6. Corrections to priors

- Material Web is not archived: "maintenance mode pending new maintainers". "Expressive versus productive" is not an official Spectrum 2 term; the official concept is attention hierarchy. Linear's write-up says nothing about keyboard focus or responsive behaviour.
- DSH's "dynamic layout" is a deterministic docking engine and a responsive frame, not model-driven. `AshA2ui.Canvas` exists as a dev-only surface (`lib/ash_enterprise_web/live/canvas_live.ex`, `deps/ash_a2ui/priv/js/ash_canvas_graph.js`).
- OpenBridge alert colours fail AA as text (warning 2.16:1 on the `day` surface); mixing toward the active ink repairs it (50 % success 11.52 | 6.97, 80 % warning-text 6.20 | 6.95).
- `ash_acceptance` is adopted on main (spec `OFF-1`, lock, `.sdlc` export), not pending.
- elkjs: ONT-20 (decision D8) recorded it as accepted by default; ONT-49 found it passes a strict CSP. Excluded here on its EPL-2.0 licence; the open licence line on ONT-20 records that.

## 7. Open questions

- **Which permissive foundation wins the probe?** The harness is finished (2026-12-08): it waits for
  element upgrades, reads themed colours through shadow roots, sets each vendor's tokens on the control
  and every element inside it (registered custom properties do not inherit), and uses each vendor's own
  label mechanism (`label` for Vaadin and Carbon, `accessible-name` for UI5). The completed run, per
  candidate: **Vaadin core** — tags, one `lit`, theme (the set colour reaches host and control), compact
  32/32 px, axe clean, gzip 124 860 B; fails only **compact for a text field that carries a visible
  label** (56 px — the label rides on the control). **IBM Carbon** — tags, one `lit`, compact 32/32 px
  (`size="sm"`), axe clean, gzip 263 463 B; fails only **themeability by CSS custom properties** — its
  compiled literals ignore `--cds-button-primary` even set on every element of the control; theming
  means Carbon's theme classes or an SCSS recompile. **SAP UI5** — tags (with the v2 `ui5-combobox`
  name), one `lit`, theme (`--sapButton_Emphasized_Background` reaches the control), compact 24/26 px,
  gzip 270 301 B; fails only **axe contrast on the emphasized button** — a host that re-colours the
  background gets 1.13:1 (`fg #0064d9` on `bg #006fde`), and neither `--sapButton_Emphasized_TextColor`
  nor `--sapContent_ContrastTextColor` reaches the text. Each candidate fails exactly one of checks 1–4,
  so by ADR 0090's rule **no external base is adopted now; the stock catalog stays**, and Vaadin core
  remains the first candidate for the element swaps when its failing check is fixed (or OpenBridge on
  2027-05-11).
- **When does OpenBridge's code become adoptable?** Release 2.1.1 turns Apache-2.0 on 2027-05-11; re-run the probe then.
- **Does a second journey framing make phone-width behaviour acceptance evidence?** The lock pins 1280×800; a JRN ticket asks for 390×844.
- **Should `layout` and `:chart` join the dynamic vocabulary?** Not yet (ADR 0094); a second composed use first.
- **Does an acceptance item id map to a Plane work item?** Raised as a governance tension, not decided here.

## 8. What the board already holds

No ticket specifies a chart; none carries the `layout` entity or the table contract. Nearest asks, by decision:

- Element base (0090): none on the board; the npm swap question lives on A2UI-14/A2UI-15.
- Work surfaces (0091): ONT-87 (Why surface), ONT-139 (SavedSet saves the query, not layout), PROD-40 (resizable panes, superseded), JRN-93 (host acceptance criteria), JRN-44/JRN-75/JRN-89 (manifest anchors).
- Attention (0092): PROD-38 (queue badge), S1-86/CLIN-25 (synthetic-set banner), AEG-95/ONT-132 (unknown never a pass).
- Charts (0093): AST-175 (forecast band), PROD-15 (percentile bands), S1-71 (probabilities as scalars), S1-77 (automated share as `:report`), S1-83, AEG-67/AEG-76 (band tables).
- Table contract (0095): PROD-35, JRN-96, JRN-104, ONT-124, AEG-123, A2UI-16 (clipping defect).

## Sources

Checked 2026-12-06. Component packages: [Vaadin `README.md`](https://raw.githubusercontent.com/vaadin/web-components/main/README.md) / [`ACCESSIBILITY.md`](https://raw.githubusercontent.com/vaadin/web-components/main/ACCESSIBILITY.md), [Carbon `package.json`](https://raw.githubusercontent.com/carbon-design-system/carbon/main/packages/web-components/package.json), [UI5 `base/package.json`](https://raw.githubusercontent.com/SAP/ui5-webcomponents/main/packages/base/package.json) / [theming](https://ui5.github.io/webcomponents/docs/advanced/theming-part2), [iX `ARCHITECTURE.md`](https://github.com/siemens/ix/blob/main/ARCHITECTURE.md) / [grid guide](https://ix.siemens.io/docs/components/grid/guide.md), [Spectrum](https://github.com/adobe/spectrum-web-components), [Lion `README.md`](https://raw.githubusercontent.com/ing-bank/lion/master/README.md), [OpenBridge `LICENSE.txt`](https://github.com/Ocean-Industries-Concept-Lab/openbridge-webcomponents/blob/stable/LICENSE.txt), [Plot `plots.md`](https://github.com/observablehq/plot/blob/main/docs/features/plots.md). Design concepts: [OpenBridge alerts](https://www.openbridge.no/cases/alerts), [advice](https://www.openbridge.no/cases/advice-system), [integration system](https://www.openbridge.no/cases/integration-system); [SAP Flexible Column Layout](https://github.com/SAP-docs/sapui5/blob/main/docs/10_More_About_Controls/types-of-layout-3b9f760.md), [worklist](https://www.sap.com/design-system/fiori-design-web/v1-148/page-types/floorplans/work-list), [list report](https://www.sap.com/design-system/fiori-design-web/v1-142/page-types/floorplans/list-report-floorplan-sap-fiori-element/usage), [empty states](https://www.sap.com/design-system/fiori-design-web/v1-120/foundations/best-practices/global-patterns/designing-for-empty-states); [deepseek-harness](https://github.com/deepseek-ai/deepseek-harness); [Blueprint](https://github.com/palantir/blueprint); [Spectrum attention hierarchy](https://spectrum.adobe.com/foundations/attention-hierarchy); [Linear redesign](https://linear.app/now/how-we-redesigned-the-linear-ui); [Carbon design system](https://carbondesignsystem.com); [Siemens iX](https://ix.siemens.io). Generative UI: [Portal UX Agent](https://arxiv.org/abs/2511.00843), [AUI-Gym](https://arxiv.org/abs/2511.15567), [A2UI v1.0](https://a2ui.org/specification/v1.0-a2ui/), [MCP Apps](https://github.com/modelcontextprotocol/ext-apps/blob/main/specification/2026-01-26/apps.mdx), [ACP v1](https://agentclientprotocol.com/protocol/v1/overview), [bpmn.io licence](https://bpmn.io/license/).
