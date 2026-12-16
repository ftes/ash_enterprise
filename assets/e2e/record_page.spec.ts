import {expect, test, type Page} from "@playwright/test"
import {signIn} from "./support/sign_in"

/**
 * One page for one record of any type (`/app/r/:surface/:id`), opened from Explore's list.
 *
 * Who may open which record, and what is left out for whom, is proved in ExUnit. Here it is
 * the page that is proved: a record of the legacy estate and one with lists of others each
 * draw their values, a link leads on, and at 390 px nothing is wider than the screen.
 *
 * Seed state: the legacy estate's tenant with the flags `ont_explore` and `ont_record_page`
 * on (the CI step that seeds says how).
 */

const admin = (page: Page) => signIn(page, {email: "admin@legacy.example", password: "password1234"})

async function openFirst(page: Page, type: string) {
  await page.goto(`/app/explore?type=${type}`)
  await page.locator(`a[href*="/app/r/"]:visible`).first().click()
  await page.waitForURL(/\/app\/r\//)
  await expect(page.getByText("Created on").first()).toBeVisible()
}

const tooWide = (page: Page) =>
  page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)

for (const width of [1440, 390]) {
  test.describe(`at ${width} px`, () => {
    test.use({viewport: {width, height: 844}})

    test("a record of the legacy estate has a page, as any other does", async ({page}) => {
      await admin(page)
      await openFirst(page, "AshEnterprise.Legacy.User")

      // The record's name is the heading, and its type the small word over it.
      const heading = page.getByRole("heading", {level: 1})
      await expect(heading).toBeVisible()
      await expect(heading).not.toHaveText("User")
      // A façade's type says what it stands for: "User (" and its area.
      await expect(page.locator("[data-a2ui-eyebrow]")).toContainText(/^User \(/)
      await expect(page.getByText("@corp.example").first()).toBeVisible()
      expect(await tooWide(page)).toBeLessThanOrEqual(0)
    })

    test("a record's lists lead to the records in them", async ({page}) => {
      await admin(page)
      await openFirst(page, "AshEnterprise.Security.Role")

      await expect(page.getByText("Role privileges").first()).toBeVisible()
      expect(await tooWide(page)).toBeLessThanOrEqual(0)

      const from = page.url()
      await page.locator(`a[href*="/app/r/AshEnterprise.Security.RolePrivilege/"]:visible`).first().click()
      await page.waitForURL((url) => url.href !== from)
      await expect(page.getByText("Created on").first()).toBeVisible()
      expect(await tooWide(page)).toBeLessThanOrEqual(0)
    })
  })
}
