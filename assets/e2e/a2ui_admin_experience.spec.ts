import {test, expect} from "@playwright/test"
import AxeBuilder from "@axe-core/playwright"
import {signIn} from "./support/sign_in"

/**
 * The A2UI experience layer (v2 + admin catalog) on a real surface.
 *
 * Target surface: /app/teams. Deliberately NOT /app/users -- that surface is
 * browse-only (the users table has no form component, and the User resource's
 * write actions are the authentication flows, not a generic update), so it
 * cannot exercise the create/view/edit task modes. Teams declares a form with
 * both actions, which is what the task-mode contract needs.
 *
 * Everything below asserts INSIDE the Lit components: the renderer uses open
 * shadow roots and Playwright's engines pierce those natively, so the
 * locators read the semantic components' rendered DOM (the `<table>` inside
 * `ash-admin-data-grid`, the `<dl>` inside `ash-admin-record-panel`, ...).
 * Inputs are found by their labels. The component ids
 * (`form_input_name`, `query_search_input`) are the encoder's contract, but the
 * `<id>-input` DOM ids the admin catalog derived from them are the renderer's
 * to assign: the pinned 1.0 renderer gives the element inside a form section its
 * own `a2ui-n<N>` id, so a label is the stable handle.
 *
 * Seed state: the tenant seeder provisions one team ("Example Corp (All
 * Users)"). The edit flow runs against a team THIS spec creates, so the run
 * is repeatable; it leaves its QA team behind (the surface has no delete
 * row action -- destroying data is out of scope for a browse tier).
 */

/**
 * The surface mounts over a LiveView push-event round trip, so the grid is
 * what says the page is ready. Not `networkidle`: the live connection can
 * keep the network busy past any idle window, and the wait then never ends.
 */
function nameInput(page) {
  return page.locator("ash-admin-record-panel").getByRole("textbox", {name: "Name", exact: true})
}

async function gotoTeams(page) {
  await page.goto("/app/teams")
  const grid = page.locator("ash-admin-data-grid table")
  await expect(grid).toBeVisible({timeout: 15_000})
}

test.describe.serial("a2ui admin experience", () => {
  let context
  let page

  test.beforeEach(async ({browser}) => {
    // An explicit context: @axe-core/playwright refuses to run against a
    // page whose context was created implicitly by browser.newPage().
    context = await browser.newContext()
    page = await context.newPage()
    await signIn(page)
  })

  test.afterEach(async () => {
    await context.close()
  })

  test("entity page renders a semantic admin surface", async () => {
    await gotoTeams(page)

    // The page shell is the semantic EntityPage, and the grid is a REAL
    // table with an accessible name derived from the surface's collection
    // label.
    await expect(page.locator("ash-admin-entity-page")).toBeVisible()
    const table = page.locator("ash-admin-data-grid table")
    await expect(table).toBeVisible()
    await expect(table).toHaveAttribute("aria-label", "team")
    await expect(table.locator("thead th")).toContainText(["Name", "Team type"])

    // Row identity is stable: each row carries the record id in its DOM id.
    const firstRow = table.locator("tbody tr").first()
    const rowId = await firstRow.getAttribute("id")
    expect(rowId).toMatch(/^row-[0-9a-f-]+$/)
    await page.waitForTimeout(500)
    expect(await firstRow.getAttribute("id")).toEqual(rowId)
  })

  test("no pagination chrome for the small dataset", async () => {
    await gotoTeams(page)

    // One seeded team, page size 25: the semantic Pagination is bound but
    // renders nothing when the query state says visible=false. The element
    // exists in the tree; the CHROME must not.
    await expect(page.locator("ash-admin-pagination")).not.toBeVisible()
    await expect(page.locator("ash-admin-empty-state")).not.toBeVisible()
  })

  test("create flow: affordance, labeled panel, cancel returns to browse", async () => {
    await gotoTeams(page)

    // No panel while browsing.
    await expect(page.locator("ash-admin-record-panel")).not.toBeVisible()

    await page.getByRole("button", {name: "Create team"}).click()
    const panel = page.locator("ash-admin-record-panel")
    await expect(panel).toBeVisible()

    // Mode heading: an accessible, focused panel title.
    await expect(panel.locator("section.panel")).toHaveAttribute("aria-label", "Create team")
    await expect(panel.locator("[data-panel-heading]")).toHaveText("Create team")

    // The primary action is the action bar's own button -- distinct from the
    // page-level create affordance.
    await expect(
      page.locator("ash-admin-action-bar").getByRole("button", {name: "Create team"})
    ).toBeVisible()

    // Cancel returns to browse.
    await page.locator("ash-admin-action-bar").getByRole("button", {name: "Cancel"}).click()
    await expect(panel).not.toBeVisible()
  })

  test("view flow: read-only field group, no submit control", async () => {
    await gotoTeams(page)

    await page.getByRole("button", {name: "View"}).first().click()
    const panel = page.locator("ash-admin-record-panel")
    await expect(panel).toBeVisible()
    await expect(panel.locator("section.panel")).toHaveAttribute("aria-label", "View team")

    // Read-only values render as a group of field displays -- text
    // semantics, never disabled inputs.
    const fields = panel.locator("div.panel-fields")
    await expect(fields).toBeVisible()
    await expect(fields.locator("ash-admin-field-display").first()).toBeVisible()
    await expect(panel.locator("input, select, textarea")).toHaveCount(0)

    // And no submit control anywhere in view mode.
    await expect(
      page.locator("ash-admin-action-bar").getByRole("button", {name: /Save|Create/})
    ).toHaveCount(0)
  })

  test("edit flow: save changes round-trip lands with typed feedback", async () => {
    await gotoTeams(page)

    // Create a team of our own so the edit target is deterministic and the
    // seeded tenant data is not renamed out from under the next run.
    const teamName = `QA Team ${Date.now()}`

    await page.getByRole("button", {name: "Create team"}).click()
    await nameInput(page).fill(teamName)
    await page.locator("ash-admin-action-bar").getByRole("button", {name: "Create team"}).click()

    const banner = page.locator("ash-admin-status-banner")
    await expect(banner).toBeVisible()
    await expect(banner).toContainText("Created successfully")

    // The success path closes the panel and refreshes the collection.
    await expect(page.locator("ash-admin-record-panel")).not.toBeVisible()
    const createdRow = page
      .locator("ash-admin-data-grid tbody tr")
      .filter({hasText: teamName})
    await expect(createdRow).toHaveCount(1)

    // Edit it: the panel opens in edit mode with the record's values. The
    // Edit control may sit behind the row's More actions menu (contract row
    // 3, and a compact list keeps one action inline) — a menu item is
    // role=menuitem, an inline one role=button.
    const reveal = createdRow.locator('[data-a2ui-reveal="actions"]')
    if (await reveal.count()) {
      await reveal.first().click()
      await createdRow.getByRole("menuitem", {name: "Edit"}).click()
    } else {
      await createdRow.getByRole("button", {name: "Edit"}).click()
    }
    const panel = page.locator("ash-admin-record-panel")
    await expect(panel.locator("section.panel")).toHaveAttribute("aria-label", "Edit team")
    await expect(nameInput(page)).toHaveValue(teamName)

    // A real edit round-trip.
    const renamed = `${teamName} (renamed)`
    await nameInput(page).fill(renamed)
    await page
      .locator("ash-admin-action-bar")
      .getByRole("button", {name: "Save changes"})
      .click()

    await expect(banner).toBeVisible()
    await expect(banner).toContainText("Updated successfully")
    await expect(page.locator("ash-admin-record-panel")).not.toBeVisible()
    await expect(
      page.locator("ash-admin-data-grid tbody tr").filter({hasText: renamed})
    ).toHaveCount(1)
  })

  test("empty state replaces the grid for a nonsense search", async () => {
    await gotoTeams(page)

    await page.getByRole("textbox", {name: "Search", exact: true}).fill("zzz-no-such-team-zzz")
    await page.getByText("Apply", {exact: true}).click()

    const empty = page.locator("ash-admin-empty-state")
    await expect(empty).toBeVisible()
    await expect(empty).toContainText("No team records yet.")

    // Still no pagination chrome -- and no rows.
    await expect(page.locator("ash-admin-pagination")).not.toBeVisible()
    await expect(page.locator("ash-admin-data-grid tbody tr")).toHaveCount(0)
  })

  test("axe: browse state has no serious or critical violations", async () => {
    await gotoTeams(page)

    const results = await new AxeBuilder({page})
      .withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"])
      .analyze()

    const serious = results.violations.filter((v) =>
      ["serious", "critical"].includes(v.impact ?? "")
    )
    expect(serious).toEqual([])
  })

  test("axe: open create panel has no serious or critical violations", async () => {
    await gotoTeams(page)

    await page.getByRole("button", {name: "Create team"}).click()
    await expect(page.locator("ash-admin-record-panel")).toBeVisible()

    const results = await new AxeBuilder({page})
      .withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"])
      .analyze()

    const serious = results.violations.filter((v) =>
      ["serious", "critical"].includes(v.impact ?? "")
    )
    expect(serious).toEqual([])
  })
})
