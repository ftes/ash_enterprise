# Upstream exceptions

Code or UI that stays below its placement step on purpose. The rule is
[ADR 0070](adr/0070-upstream-first-placement.md), section 8. No row, no merge.

One row per item. A workaround for a dependency bug does not go here: it goes in
[BLEEDING-EDGE.md](BLEEDING-EDGE.md) section 3.

| Path | Step skipped | Reason | Upstream issue or PR | Owner | Exit condition | Remove by | Added |
|---|---|---|---|---|---|---|---|
| `AshEnterpriseWeb.AttentionBadge` | U1 (a surface), U2 (a catalog component) | One element in the context band, which is this app's own chrome, on pages that carry no A2UI client as well. `AshA2ui.Shell` has no place for a standing indicator, and one host uses it. What it shows is a domain read (ADR 0092). The list behind it is a generated surface. | none: host chrome | Luke Galea | A second host draws one; then it moves to the package | | 2026-12-12 |
| `AshEnterprise.Explore.Page` (`with_bulk/2`) | 2 (the package) | `AshA2ui.Dynamic` refuses bulk actions in a spec, so the actions a type's own page declares are put on the resolved surface and checked by the library's verifiers again. First use. | [ash_a2ui#179](https://github.com/lukegalea/ash_a2ui/issues/179) | Luke Galea | A spec can name an allowlisted bulk action; then the function goes | | 2026-12-14 |
| `AshEnterprise.Explore.Columns` (`nameable?/1`) | 2 (the package) | A spec cannot name a field that ends in `?`, so such a column is left out of Explore. | [ash_a2ui#298](https://github.com/lukegalea/ash_a2ui/issues/298) | Luke Galea | A spec takes the name; then the clause goes | | 2026-12-14 |
| `AshEnterpriseWeb.ExploreLive` (`#explore-forget-set`) | U2 (the package) | The saved sets are a second table of the Explore surface, over a resource of their own, and such a table may not have row actions. So a set is forgotten with a button in the strip above the records it opens. First use. | [ash_a2ui#176](https://github.com/lukegalea/ash_a2ui/issues/176) | Luke Galea | A table of another resource takes row actions; then the button goes | | 2026-12-14 |
| `AshEnterpriseWeb.ShellComponent` | U2 (the package) | The package searches records by a reference (`AshA2ui.Shell.Search`), but its ctrl+k lists surfaces only. This component calls the package's and adds the records it found as rows. First use in this application's shell. | [ash_a2ui#146](https://github.com/lukegalea/ash_a2ui/issues/146) | Luke Galea | `AshA2ui.Shell.Component` lists the records its host's `searchable/1` finds; then the layout mounts it again and this module goes | | 2026-12-14 |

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
