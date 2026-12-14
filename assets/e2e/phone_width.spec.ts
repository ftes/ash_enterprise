import {test, expect} from "@playwright/test"
import type {Page} from "@playwright/test"
import {signIn} from "./support/sign_in"
import {DEMO_ADMIN, demoPassword} from "./support/demo"

/**
 * Every page that /app lists, on a phone: none is wider than the screen. A table with more
 * columns than fit scrolls in a frame of its own (`CoreComponents.scroll_x/1`).
 *
 * The pages are read from /app, so a new surface is measured without a change here. A page that
 * is no surface is in UNLISTED; `phone_width_spec_test.exs` fails for one that is in neither.
 * A page that this administrator may not open is not measured. Seed state: the clinic-demo
 * tenant, whose pages have rows to draw.
 */

const PHONE = {width: 390, height: 844}

const UNLISTED = ["/app", "/app/explorer", "/app/models", "/app/showcase/search"]

/** What reaches past the right edge, outside a frame that scrolls, so that a failure says what to look at. */
async function tooWide(page: Page): Promise<string | null> {
  return await page.evaluate((screen) => {
    const width = document.documentElement.scrollWidth
    if (width <= screen) return null
    const past = (el: Element) => el.getBoundingClientRect().right > screen + 1
    const found = [...document.querySelectorAll("main *")]
      .filter((el) => past(el) && ![...el.children].some(past) && !el.closest(".overflow-x-auto, .overflow-auto"))
      .slice(0, 5)
      .map((el) => `<${el.localName}> ${(el.textContent ?? "").trim().replace(/\s+/g, " ").slice(0, 60)}`)
    return `${width} px: ${found.join("; ")}`
  }, PHONE.width)
}

test.use({viewport: PHONE})

test("no page is wider than a phone's screen", async ({page}) => {
  test.setTimeout(10 * 60_000)
  await signIn(page, {email: DEMO_ADMIN, password: demoPassword()})
  await page.goto("/app", {waitUntil: "networkidle"})

  const listed = await page.locator('main a[href^="/app/"]').evaluateAll((links) => [
    ...new Set(links.map((link) => new URL((link as HTMLAnchorElement).href).pathname)),
  ])
  expect(listed.length, "the pages that /app lists").toBeGreaterThan(40)

  for (const path of [...UNLISTED, ...listed]) {
    await test.step(path, async () => {
      await page.goto(path, {waitUntil: "networkidle"})
      expect(new URL(page.url()).pathname).toBe(path)
      await page.locator("[data-phx-main].phx-connected").first().waitFor({timeout: 30_000})
      await page.evaluate(() => new Promise((drawn) => requestAnimationFrame(() => requestAnimationFrame(drawn))))
      expect.soft(await tooWide(page), `${path} is wider than the screen`).toBeNull()
    })
  }
})
