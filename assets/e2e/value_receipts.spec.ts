import {expect, test, type Page} from "@playwright/test"
import {demoPassword} from "./support/demo"
import {signIn} from "./support/sign_in"

/**
 * Where a value came from, opened beside the value (ADR 0078): the receipt drawer on
 * the golden records, the steward queue and the Why page.
 *
 * What a source may answer and to whom is proved in ExUnit. Here it is the page that is
 * proved, by the keyboard alone: the button beside a value opens its receipt and the
 * receipt takes the focus, Escape gives the focus back to the button, the address in
 * the URL opens the same receipt, and at 390 px nothing is wider than the screen.
 *
 * Seed state: `mix ash_enterprise.demo`, whose why demo gives one steward a golden
 * record and a match candidate of their own, with the flags `ont_why` and
 * `ont_steward_why` on for that tenant (the CI step that seeds says how).
 */

const STEWARD = "mdm-why-steward@example.com"

const steward = (page: Page) => signIn(page, {email: STEWARD, password: demoPassword()})

const buttons = (page: Page) => page.getByRole("button", {name: /^Receipt for /})
const receipt = (page: Page) => page.getByRole("dialog", {name: "Where this came from"})

// The queue's one candidate names the golden record it may duplicate, and links to it: on
// its card on a phone, and on a wide screen, where the queue is a narrow compact table that
// keeps only the columns that fit, in the evidence beside it once it is selected.
async function openGolden(page: Page, {select}: {select: boolean}) {
  await page.goto("/app/mdm")
  if (select) await page.getByRole("button", {name: "Select candidate"}).first().click()
  await page.locator('a[href^="/app/r/mdm_golden/"]:visible').first().click()
  await page.waitForURL(/\/app\/mdm\/golden\?/)
}

const address = (page: Page) => new URL(page.url()).searchParams.get("ctx[receipt]")

test("the keyboard opens a receipt, and Escape gives the focus back", async ({page}) => {
  await steward(page)
  await openGolden(page, {select: true})

  const button = page.getByRole("button", {name: "Receipt for Name"})
  await button.focus()
  await page.keyboard.press("Enter")

  await expect(receipt(page)).toBeVisible()
  await expect(receipt(page).getByRole("listitem").first()).toBeVisible()
  await expect.poll(() => address(page)).toMatch(/\/id\/person\/[0-9a-f-]{36}#name$/)
  await expect.poll(() => focusIn(page, "ash-admin-receipt-drawer")).toBe(true)

  await page.keyboard.press("Escape")
  await expect(receipt(page)).toBeHidden()
  await expect.poll(() => address(page)).toBeNull()
  await expect(button).toBeFocused()
})

test("the address opens the receipt of a score, and the same one on the Why page", async ({page}) => {
  await steward(page)
  await page.goto("/app/mdm")
  await buttons(page).first().click()
  await expect(receipt(page)).toBeVisible()

  const asked = await page.waitForFunction(() =>
    new URL(location.href).searchParams.get("ctx[receipt]"),
  )
  const value = (await asked.jsonValue()) as string
  expect(value).toContain("/id/match_candidate/")
  const said = await receipt(page).getByRole("listitem").allInnerTexts()
  expect(said.length).toBeGreaterThan(0)

  for (const path of ["/app/mdm", "/app/why"]) {
    await page.goto(`${path}?ctx[receipt]=${encodeURIComponent(value)}`)
    await expect(receipt(page)).toBeVisible()
    expect(await receipt(page).getByRole("listitem").allInnerTexts()).toEqual(said)
  }
})

test("an address that opens nothing says so, and nothing more", async ({page}) => {
  await steward(page)
  const nobody = "00000000-0000-4000-8000-000000000000"
  const base = new URL(page.url()).origin

  for (const value of [`${base}/id/person/${nobody}#name`, `${base}/id/finding/${nobody}#status`, "x"]) {
    await page.goto(`/app/why?ctx[receipt]=${encodeURIComponent(value)}`)
    await expect(receipt(page)).toContainText("Nothing to show for this address")
  }
})

test.describe("at 390 px", () => {
  test.use({viewport: {width: 390, height: 844}})

  test("a receipt opens from the keyboard and fits the screen", async ({page}) => {
    await steward(page)
    await openGolden(page, {select: false})

    const button = page.getByRole("button", {name: "Receipt for Name"})
    await button.focus()
    await page.keyboard.press("Enter")
    await expect(receipt(page)).toBeVisible()

    const box = await receipt(page).boundingBox()
    expect(box!.x).toBeGreaterThanOrEqual(0)
    expect(box!.x + box!.width).toBeLessThanOrEqual(390)
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390)

    await page.keyboard.press("Escape")
    await expect(receipt(page)).toBeHidden()
    await expect(button).toBeFocused()
  })
})

// Whether the focused element is inside `host`, through the shadow roots.
function focusIn(page: Page, host: string): Promise<boolean> {
  return page.evaluate((host) => {
    let element = document.activeElement
    while (element) {
      if (element.localName === host) return true
      const inner = element.shadowRoot?.activeElement
      if (!inner) return element.closest(host) !== null
      element = inner
    }
    return false
  }, host)
}
