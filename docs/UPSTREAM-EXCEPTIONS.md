# Upstream exceptions

Code or UI that stays below its placement step on purpose. The rule is
[ADR 0070](adr/0070-upstream-first-placement.md), section 8. No row, no merge.

One row per item. A workaround for a dependency bug does not go here: it goes in
[BLEEDING-EDGE.md](BLEEDING-EDGE.md) section 3.

| Path | Step skipped | Reason | Upstream issue or PR | Owner | Exit condition | Remove by | Added |
|---|---|---|---|---|---|---|---|
| `AshEnterpriseWeb.AttentionBadge` | U1 (a surface), U2 (a catalog component) | One element in the context band, which is this app's own chrome, on pages that carry no A2UI client as well. `AshA2ui.Shell` has no place for a standing indicator, and one host uses it. What it shows is a domain read (ADR 0092). The list behind it is a generated surface. | none: host chrome | Luke Galea | A second host draws one; then it moves to the package | | 2026-12-12 |
| `AshEnterprise.Explore.Page` (`with_bulk/2`) | 2 (the package) | `AshA2ui.Dynamic` refuses bulk actions in a spec, so the actions a type's own page declares are put on the resolved surface and checked by the library's verifiers again. First use. | [ash_a2ui#179](https://github.com/lukegalea/ash_a2ui/issues/179) | Luke Galea | A spec can name an allowlisted bulk action; then the function goes | | 2026-12-14 |
| `AshEnterprise.RecordPage.Page` (`head/5`), `AshEnterprise.RecordPage.Acts` | 2 (the package) | A spec of `AshA2ui.Dynamic` has no page header, so the record's name, state and actions are a list of one row. Nor can the host say there that an action asks first or refuses, so a type with such an action offers none on its record page, and the page links to the type's own. First use. | [ash_a2ui#324](https://github.com/lukegalea/ash_a2ui/issues/324) | Luke Galea | A spec takes a page header and the host's settings of an action; then the row is the header and every action is offered | | 2026-12-14 |
| `AshEnterpriseWeb.ExploreLive` (`#explore-forget-set`) | U2 (the package) | The saved sets are a second table of the Explore surface, over a resource of their own, and such a table may not have row actions. So a set is forgotten with a button in the strip above the records it opens. First use. | [ash_a2ui#176](https://github.com/lukegalea/ash_a2ui/issues/176) | Luke Galea | A table of another resource takes row actions; then the button goes | | 2026-12-14 |
| `AshEnterpriseWeb.A2ui.MissionUI` (`:events`) | U2 (the package) | A table drawn as a timeline writes each moment as an ISO date, unlike the page's datetime fields, which the client writes in the reader's format. So what happened in a run is a list in time order with its moment as a datetime field, and not a timeline. First use. | [ash_a2ui#333](https://github.com/lukegalea/ash_a2ui/issues/333) | Luke Galea | A timeline's moment is written as a datetime field is; then the list is a timeline again | 2027-01-31 | 2026-12-15 |
| `AshEnterpriseWeb.A2ui.MissionUI` (`:criteria`), `AshEnterprise.Execution.MissionCriterion` (`found`) | U2 (the package) | A table cannot leave an empty value out of a row, so a reason that only some criteria have would be an empty cell or caption on most rows. Why a verdict is not known and what the check found are one field, which always has a value. First use. | [ash_a2ui#335](https://github.com/lukegalea/ash_a2ui/issues/335) | Luke Galea | A row can leave out an empty value; then they may be two fields again | 2027-01-31 | 2026-12-15 |

Columns:

- **Path:** the file or module that is the exception.
- **Step skipped:** the placement step it should have used (1 to 4, or U1 to U3 for UI).
- **Reason:** what was tried and why upstream is wrong or too early. "It was faster" is not a reason.
- **Upstream issue or PR:** a link. A row added under ADR 0070 section 7 (d) links the open draft PR.
- **Owner:** the person who merged the change that added the row.
- **Exit condition:** what must be true for the row to go away.
- **Remove by:** a date (YYYY-MM-DD). For a section 7 (d) row, no later than the package's next pin bump here.
- **Added:** YYYY-MM-DD. For a section 7 (d) row, the day the row was added.

Only a step-4 or U3 item that is truly domain may leave "Exit condition" and "Remove by" empty.
