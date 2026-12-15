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
 *
 * A page that takes an id is measured on one record, found among the links the listed pages
 * draw (RECORDS, each written as the router writes it). One that names a parameter in `each`
 * is measured once per value of it: one artifact of each type. One that names `sameIdAs` is
 * opened with the id of that other page's record. The record page (`/app/r/:surface/:id`) is
 * on only for the legacy estate's administrator (the `ont_record_page` flag), and the rule sets
 * are that estate's (`mix ash_enterprise.compliance.seed`), so those are opened there.
 * `phone_width_spec_test.exs` fails for a page with an id that is named nowhere here.
 */

const PHONE = {width: 390, height: 844}

const UNLISTED = ["/app", "/app/explorer", "/app/models", "/app/showcase/search"]

const RECORDS: {route: string; each?: string; sameIdAs?: string}[] = [
  {route: "/app/artifacts/:type/:id", each: "type"},
  {route: "/app/instances/:id"},
  {route: "/app/missions/:id"},
  {route: "/app/processes/:key/designer"},
  {route: "/app/decisions/:key/editor"},
  {route: "/app/decisions/:key/try"},
  {route: "/app/recovery/:id"},
  {route: "/app/time-travel/people/:id"},
  {route: "/app/time-travel/subjects/:id", sameIdAs: "/app/time-travel/people/:id"},
]

/** Pages with an id that no listed page links to in the seed, and why they are not measured. */
const UNREACHED: Record<string, string> = {
  "/app/agent/:id": "a conversation with the assistant: the seed starts none",
  "/app/mine/:id": "an app a person pinned: the seed pins none",
}

/** Pages too wide on a phone whose fix belongs to a package, and what reaches past the edge. */
const KNOWN_WIDE: Record<string, string> = {
  "/app/processes/:key/designer": "the BPMN designer's toolbar (ash_bpmn) does not wrap: its last button",
}

const RECORD_PAGE = "/app/r/:surface/:id"

/** The route `path` is a record of, with the value of its `each` parameter, or null. */
function recordOf(path: string): string | null {
  for (const {route, each} of RECORDS) {
    const names: string[] = []
    const pattern = route.replace(/:([a-z_]+)/g, (_match, name) => (names.push(name), "([^/]+)"))
    const match = new RegExp(`^${pattern}$`).exec(path)
    if (match) return each ? `${route} ${each}=${match[names.indexOf(each) + 1]}` : route
  }
  return null
}

/** Waits until the page is connected and drawn. */
async function drawn(page: Page) {
  await page.locator("[data-phx-main].phx-connected").first().waitFor({timeout: 30_000})
  await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))))
}

async function linksOn(page: Page): Promise<string[]> {
  return await page.locator('main a[href^="/app/"]').evaluateAll((links) =>
    links.map((link) => new URL((link as HTMLAnchorElement).href).pathname),
  )
}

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

  const records = new Map<string, string>()
  for (const [route, why] of Object.entries(UNREACHED)) {
    test.info().annotations.push({type: "not measured", description: `${route}: ${why}`})
  }

  for (const path of [...UNLISTED, ...listed]) {
    await test.step(path, async () => {
      await page.goto(path, {waitUntil: "networkidle"})
      expect(new URL(page.url()).pathname).toBe(path)
      await drawn(page)
      expect.soft(await tooWide(page), `${path} is wider than the screen`).toBeNull()

      for (const link of await linksOn(page)) {
        const record = recordOf(link)
        if (record && !records.has(record)) records.set(record, link)
      }
    })
  }

  for (const {route, sameIdAs} of RECORDS) {
    const source = sameIdAs && records.get(sameIdAs)
    if (source) records.set(route, route.replace(":id", source.split("/").pop()!))
  }

  for (const {route} of RECORDS) {
    const found = [...records.keys()].some((record) => record.split(" ")[0] === route)
    expect.soft(found, `no page /app lists links to a record of ${route}`).toBe(true)
  }

  for (const [record, path] of records) {
    await test.step(`${record}: ${path}`, async () => {
      await page.goto(path, {waitUntil: "networkidle"})
      expect(new URL(page.url()).pathname).toBe(path)
      await drawn(page)
      const wide = await tooWide(page)
      const known = KNOWN_WIDE[record.split(" ")[0]]
      if (known) test.info().annotations.push({type: "known too wide", description: `${path}: ${known} (${wide})`})
      else expect.soft(wide, `${path} (${record}) is wider than the screen`).toBeNull()
    })
  }
})

test(`a record on its own page (${RECORD_PAGE}), and a rule set, are no wider than the screen`, async ({page}) => {
  await signIn(page, {email: "admin@legacy.example", password: "password1234"})

  const opened = [
    {from: "/app/explore?type=AshEnterprise.Legacy.User", link: "/app/r/"},
    {from: "/app/artifacts", link: "/app/artifacts/rule_set/"},
  ]

  for (const {from, link} of opened) {
    await test.step(`${link} from ${from}`, async () => {
      await page.goto(from, {waitUntil: "networkidle"})
      await page.locator(`a[href*="${link}"]:visible`).first().click()
      await page.waitForURL((url) => url.pathname.startsWith(link))
      await drawn(page)
      expect.soft(await tooWide(page), `${page.url()} is wider than the screen`).toBeNull()
    })
  }
})
