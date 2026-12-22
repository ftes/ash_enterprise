# ADR 0091 — A work surface is a column layout declared on the surface

- **Status:** accepted (2026-12-06)
- **Date:** 2026-12-06
- **Related:** [ADR 0033](0033-experience-layer-adoption.md) (the experience layer),
  [ADR 0054](0054-mdm-stewardship-is-system-one.md) (MDM stewardship is System One),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0086](0086-a-journey-is-one-declaration-with-proven-projections.md) (journeys and their projections)

- **Amendment 2026-12-07 (compact lists):** a record inspector's list declares
  `display :compact` — judged against the window, it stays a grid in its narrow column, and in a container
  narrower than 48rem it draws compact: single-line rows, the leading columns that fit, the first row action alone
  beside More actions. A layout whose columns name the selection context opens on its list column while nothing
  is selected (`splitView.listColumn`) and returns to it when the selection clears. The row whose record is open
  carries `aria-current="true"` and the row-active background. Adopted on twelve surfaces: the steward queue plus
  the record inspectors on `/app/users`, `/app/acknowledgements`, `/app/audit`, `/app/business-units`,
  `/app/compliance/catalogs`, `/app/credentialing`, `/app/mdm/match-rules`, `/app/teams`,
  `/app/judgments/question-proposals`, `/app/webhook-deliveries` and `/app/webhook-endpoints`.
- **Amendment 2026-12-12 (rows):** a layout may have a second row. `column` takes `row: 1 | 2` (default 1). A
  layout has at most two rows and six columns; a row has two or three columns, or one when there are two rows.
  Exactly one column is `expanded` in the whole layout, not one per row. Each row is divided by its own columns'
  `min` and `weight`. From 64rem of container both rows show in full. Below 64rem there is one tab strip over every
  column, in declared order: from 48rem the active and the expanded column show, stacked when they are in different
  rows, and below 48rem only the active one. A layout without `row` compiles and encodes as before. The second row
  is for what is read across the columns above it, such as a history or a log; it is not a sixth archetype. A
  component kind becomes placeable in the change that adds the component. Needs `ash_a2ui` admin catalog 3.50.0.
  No surface declares a second row yet.

## Context

A review surface needs its panes side by side — a queue, the record under review, the evidence. Every pane is
declarable today: `context` + `select_context` + `:detail` for queue → record, related tables through
`context_filter` / `require_context`, row actions with `visible_when` and `prompt_fields`, deep links
`?ctx[<context>]=<id>`. What is not declarable is the arrangement. Context pickers render top of page; the one
side-by-side precedent is `documentPane`. No surface is a true three-pane; the closest,
`AshEnterpriseWeb.A2ui.MdmStewardUI` (`/app/mdm`), is a table and one flat detail.

Upstream gives the shape: SAP Fiori's Flexible Column Layout — columns "can never have equal width … One of the
pages is always larger (expanded)", one column below 600 px, two to 1023 px, three from 1024 px; OpenBridge's
integration system — many apps, one navigation, one context selector; the DeepSeek harness's `ui-layout` — a
three-column frame where the right column concedes space before the center. The five surfaces the board asks for
(exception inbox AEG-110 with rows AEG-108, AEG-109, AEG-124; approval review ONT-105; comparison ONT-103, AEG-59)
are all compositions of panes that already exist.

## Decision

- A `layout` entity places two or three columns of existing components side by side. Exactly one column is
  `expanded`; columns are never equal. One column below 48rem of container, two from 48rem, three from 64rem.
- Five archetypes are compositions over existing entities, not new component types: **work queue** (Fiori
  worklist), **record inspector** (object page), **comparison view**, **approval review**, **exception inbox**.
  An exception inbox is what a person must supply to settle an unknown (AEG-110: the review list is
  `status_questions/2`), and its row shows the maker, the checker, the version hash and every attempt, refusals
  with the refusing rule included (AEG-108, AEG-109, AEG-124). An approval review is queue | proposal | evidence
  (ONT-105). A comparison view puts a baseline beside a candidate, and a simulated series is labelled as simulated
  (ONT-103, AEG-59). The review archetype is built here on the steward queue; the other four follow as surfaces
  declare them.
- Selection stays in the address (`?ctx[...]`), server-authoritative. Layout state is not persisted: it follows the
  container, as DSH's frame does ("Layout state resets on reload"). A saved set saves the query and the selected
  context, never layout state (ONT-139); PROD-40's resizable, viewer-persisted panes are superseded by this.
- The shell is one navigation and one context selector across apps (OpenBridge's integration system), with the
  current tenant named in the header (iX). Not built here; ONT-127 decides whether the launcher groups by layer or
  by app.
- Every work surface is reviewed through two lenses: disclosure across audiences, and unknown never shown as
  allowed (ONT-132). Hidden types are absent from the payload and from the text, never greyed out (ONT-119).
- A deep link kept one Why surface with no new component (ONT-87). `layout` makes a Why *pane* declarable; it
  stays a deep link until a second use exists (ADR 0070's 0/1/N).
- No new surface is declared here, so no new flag key: flags gate surfaces and never authorize (ONT-44).
- Acceptance is the test from the brief: with a long queue, several exceptions and a narrow viewport, the steward
  can tell what needs attention, why, and what they can do next without losing their place. The criteria are the
  host's own `AshAcceptance.Spec` (`AshEnterprise.Acceptance.MdmStewardReview`, item `MDM-1`):

| id | risk | given / when / then |
|---|---|---|
| MDM-1/AC-1 | high | given candidates waiting for a verdict, when a steward opens one in the queue, then the queue, the pair and the evidence are on one screen |
| MDM-1/AC-2 | high | given a candidate that is not the same person, when the steward rejects the match, then the candidate is rejected and the queue no longer lists it |
| MDM-1/AC-3 | high | given a candidate that is the same person, when the steward confirms the match, then the staged record is merged into the golden one |
| MDM-1/AC-4 | high | given a candidate the steward cannot decide, when they mark it unsure, then their verdict is recorded and the candidate stays open |
| MDM-1/AC-5 | medium | given a steward whose language is French, when they open the queue, then every label on it is in French |

  What the vocabulary cannot observe is proven by the browser tier and the Playwright spec instead, and is named
  here as such: the address keeping a selection across a reload, the tab strip and focus at 390px, three panes side
  by side at desk width, axe at 1440px and 390px, and the audit row's correlation id. A criterion the vocabulary
  cannot observe is not written into the spec, because `plan --check` fails `unreachable`: unknown is not pass.
- Not built here, recorded as the next increments: a record-bound action bar (actions stay on the queue row),
  advancing the selection after a verdict outside the table contract, a `graph` component (ADR 0093), and a second
  framing for journeys — the lock pins 1280×800, so phone-width behaviour cannot yet be acceptance evidence.

## Does it consume ActorContext?

No new consumption. The columns show what the surface's reads already returned as the actor; the reason a row gives
for a hidden action reads `ActorContext` only.

## Consequences

A review surface is one declaration instead of a hand-written page. The manifest gains column anchors
(`l.tab.<column>`), so journeys and tours can name a column as they name a table. Layout behaviour is testable
once, in the catalog, instead of per surface. The five archetypes constrain what a new surface may invent: a
surface that is none of them is a tension to raise, not a sixth archetype to add quietly. Selection-in-address
keeps deep links working and the back button meaningful.

## Reversal

Remove the `layout` entity from `ash_a2ui` and the split-view element from the catalog; surfaces fall back to
stacked rendering. Because the entity only arranges existing components, no surface loses data or actions — only
arrangement. The acceptance criteria stay valid: they observe records and text, not arrangement.
