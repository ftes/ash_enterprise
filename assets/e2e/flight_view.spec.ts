import {test, expect} from "@playwright/test"
import {signIn} from "./support/sign_in"

/**
 * The process flight view in a real browser (PROD-10): mermaid loads on
 * demand (`loadMermaid`, its own bundle), draws the `morning.brief` process
 * as an SVG, and the live marker sits on the approval step.
 *
 * Seed state: the tenant seeder's administrator (admin@example.com) with
 * today's morning brief composed, so its run waits at "Approve the brief" —
 * `mix ash_enterprise.bpmn.publish`, then compose the brief from /app/today
 * (this spec composes it if the page offers the button).
 */

test("the brief approval flight view draws the process with its marker", async ({page}) => {
  await signIn(page)

  // Today looks for the day's brief after it has loaded, over the live connection, which
  // `networkidle` does not see: the Compose button, or the brief, is there some time later.
  await page.goto("/app/today")
  const compose = page.locator("#compose-brief")
  const brief = page.getByText("Waiting for your approval").first()
  await expect(compose.or(brief).first()).toBeVisible({timeout: 15_000})
  if (await compose.isVisible()) {
    await compose.click()
    // The compose runs as a task of this page, and ends with it if the page is left first.
    // The prompt goes once the brief is written.
    await expect(compose).toBeHidden({timeout: 15_000})
  }

  await page.goto("/app/flights/briefs", {waitUntil: "networkidle"})

  const diagram = page.locator("ash-admin-live-diagram")
  await expect(diagram).toBeVisible({timeout: 15_000})

  // Mermaid drew the process: an SVG holding the definition's own step names.
  const svg = diagram.locator("svg").first()
  await expect(svg).toBeVisible({timeout: 20_000})
  await expect(svg).toContainText("Approve the brief")

  // The live marker: waiting, on the approval step. A job takes the run there, and the page
  // moves the marker when it does.
  const marker = diagram.locator('.marker[data-status="waiting"]').first()
  await expect(marker).toBeVisible({timeout: 20_000})

  await page.screenshot({path: process.env.E2E_SCREENSHOT ?? "test-results/flight_view.png", fullPage: true})

  // The marker opens that run's own flight view, through the deep link.
  await marker.click()
  await page.waitForURL(/\/app\/flights\?ctx/, {timeout: 15_000})

  const run = page.locator("ash-admin-live-diagram")
  await expect(run.locator("svg").first()).toContainText("Approve the brief", {timeout: 20_000})
  await expect(run.locator('.marker[data-status="waiting"]')).toHaveCount(1)
})
