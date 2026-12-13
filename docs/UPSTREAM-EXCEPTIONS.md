# Upstream exceptions

Code or UI that stays below its placement step on purpose. The rule is
[ADR 0070](adr/0070-upstream-first-placement.md), section 8. No row, no merge.

One row per item. A workaround for a dependency bug does not go here: it goes in
[BLEEDING-EDGE.md](BLEEDING-EDGE.md) section 3.

| Path | Step skipped | Reason | Upstream issue or PR | Owner | Exit condition | Remove by | Added |
|---|---|---|---|---|---|---|---|
| `AshEnterpriseWeb.AttentionBadge` | U1 (a surface), U2 (a catalog component) | One element in the context band, which is this app's own chrome, on pages that carry no A2UI client as well. `AshA2ui.Shell` has no place for a standing indicator, and one host uses it. What it shows is a domain read (ADR 0092). The list behind it is a generated surface. | none: host chrome | Luke Galea | A second host draws one; then it moves to the package | | 2026-12-12 |
| `AshEnterprise.Platform.TenantReferences` and `AshEnterprise.Platform.Changes.OwnTenantReferences` | 2 (the package) | The base resource builder is `ash_platform`'s, and what keeps a person's references in their tenant belongs beside it. The fault was open, so the check ships here while the package change is reviewed. What stays after the move is this app's: whose a person or a fact is (`AshEnterprise.Security.TenantRows`), the platform's baseline definitions and who places a person in no unit. | [ash_platform#19](https://github.com/lukegalea/ash_platform/pull/19) | Luke Galea | The pin carries `AshPlatform.Security.TenantReferences`: the base names it and these modules shrink to its callbacks | 2027-01-31 | 2026-12-13 |
| `AshEnterpriseWeb.WorldAddress` | 2 (the package) | `AshA2ui.LiveRenderer` refuses a `?world=` it cannot show on its own pages. A page that is not a renderer would ignore it and show live records under the address of a scenario (ADR 0080). Refusing that is general, and the package has nothing for it; a world could not ship here without it. | [ash_a2ui#272](https://github.com/lukegalea/ash_a2ui/issues/272) | Luke Galea | The package has the plug and the mount check; then this keeps only the words of the page | 2027-02-28 | 2026-12-13 |
| `AshEnterpriseWeb.A2ui.PlanningUI`, `complete?` left out of a run's detail | 2 (the package) | The detail of a field ending in `?` gets a component id the renderer refuses, and then nothing of the page is drawn. The field is in the table of runs. | [ash_a2ui#273](https://github.com/lukegalea/ash_a2ui/issues/273) | Luke Galea | The pin has an encoder that names it; then the field returns to the detail | 2027-02-28 | 2026-12-13 |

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
