# ADR 0095 — Every table shares one interaction contract

- **Status:** accepted (2026-12-06); built in part — row 10's sort half (an unreadable column is neither the default sort nor offered as a sort key) ships in the next catalog minor; rows 1–9 and row 10's first half (bulk re-authorizes every row) are built. **Amendment 2026-12-07 (compact lists, catalog 3.22):** row 3 gains the compact band's one inline action, and row 11 (the row whose record is open carries `aria-current`) is built
- **Date:** 2026-12-06
- **Related:** [ADR 0033](0033-experience-layer-adoption.md) (the experience layer),
  [ADR 0050](0050-neobrutalism-design-system.md) (the design system),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement)

## Context

Row behaviour today is per-surface habit, not contract. The upstream systems agree on the pieces: Siemens iX —
"checkbox selection independent of row click, row click opens detail pane/modal, actions in context menu"; SAP
Fiori — sticky toolbar and column headers, focus on the first row, "Do not disable line item actions. If an action
can't be used, hide it."; Spectrum — one filled button per row; Carbon — row sizes with header and pager locked to
them; Linear — density by alignment and restraint, not chrome. The board adds the host's own rules: a form is
offered only when `Ash.can?` passes (AEG-123); a row that cannot be decided says why (JRN-96); bulk actions are
table capabilities (JRN-104); Explore must not sort on a secured column (ONT-124); Enter selects and `a` lists
actions (PROD-35). The catalog's `dataGrid` is where every table's behaviour lives, so the contract belongs there
and reaches every table on every host.

## Decision

- One contract, in the admin catalog's `dataGrid`, reaches every table on every surface and every host; hosts write
  none of it. The ten rows:

| # | Behaviour |
|---|---|
| 1 | Rows take a visible focus ring; ArrowDown / ArrowUp move it row to row, Home / End to the ends; Enter runs the row's primary action |
| 2 | A row's checkbox toggles bulk selection only; a row click runs the primary action; one gesture never does both |
| 3 | The first two declared row actions are quiet buttons in the row; the rest sit in a "More actions" menu; `a` on a focused row opens it; in a `display :compact` list narrower than 48rem of container the first row action alone is inline |
| 4 | At most one filled button per row — the `primary_action`, when declared; every other control quiet |
| 5 | When a row leaves the grid after its action, focus moves to the next row's primary control, else the previous row's, else the grid's first control |
| 6 | The column header and the toolbar stick to the top of the surface's scroll area while rows scroll |
| 7 | Row density: `--ash-admin-grid-row-size` is `xs` 24, `sm` 32 (default), `md` 40, `lg` 48 px; header, toolbar and pager heights follow it |
| 8 | Skeleton rows while a read is pending; an empty state with a one-line reason and no primary button; an error in `/ui/feedback` |
| 9 | An action the actor cannot run is not drawn; a row left with no runnable action shows why, reading `ActorContext` only, never a query |
| 10 | A bulk action re-authorizes every row when it runs; a column the actor may not read is neither the default sort nor offered as a sort key |
| 11 | The row whose record is open carries `aria-current="true"` and the row-active background |

- The contract is the catalog's behaviour from contract 3.13.0. No property is removed, so it is an additive
  minor; a host takes it when it bumps the pin.

## Does it consume ActorContext?

No. `visible_when` and `Ash.can?` already decide which actions exist for the actor (`deps/ash_a2ui/lib/ash_a2ui.ex:2363`),
and the reason a row gives for having none reads `ActorContext` only.

## Consequences

Keyboard behaviour, action placement, density and empty states stop being per-surface decisions; a new table is
correct by construction. Surface authors write fewer decisions and the review lenses (disclosure, unknown-never-
allowed) get one place to check. The cost is that the catalog minor changes how row actions are drawn everywhere
at once — approved journey figures that show row actions need re-approval, and hosts that pin the catalog take the
contract when they bump.

## Reversal

The contract is additive over the catalog version that preceded it: a host that pins the older contract minor
keeps today's behaviour, and the catalog can ship both minors side by side (A2UI-5's versioned catalog with no
alias). Reversal is to stop moving rows of the contract forward; no host code depends on the newer rows unless it
bumps.
