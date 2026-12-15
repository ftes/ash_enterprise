import {expect, test} from "@playwright/test"
import {signIn} from "./support/sign_in"
import {DEMO_ADMIN, demoPassword} from "./support/demo"

/**
 * The missions (`/app/missions`) and one of them (`/app/missions/:id`), opened from the list.
 *
 * What each verdict means, and who may see what, is proved in ExUnit. Here it is the page
 * that is proved: a mission with a criterion met, one not met and one unknown draws each with
 * its mark, and at 390 px nothing is wider than the screen.
 *
 * Seed state: the clinic-demo tenant with the flag `ont_missions` on (the CI step that seeds
 * says how).
 */

for (const width of [1440, 390]) {
  test.describe(`at ${width} px`, () => {
    test.use({viewport: {width, height: 844}})

    test("a mission says of each criterion whether it is met, not met or unknown", async ({page}) => {
      await signIn(page, {email: DEMO_ADMIN, password: demoPassword()})
      await page.goto("/app/missions")

      // A row opens its mission through its own link: a table row on a wide screen, an item
      // of a list on a phone.
      await page
        .locator("tr, li")
        .filter({visible: true, hasText: "Record what a licence says"})
        .getByRole("link", {name: "Open"})
        .click()
      await page.waitForURL(/\/app\/missions\/[0-9a-f-]{36}$/)

      await expect(page.getByText("1 of 3 criteria met, 1 not met, 1 not known").filter({visible: true}).first()).toBeVisible()
      await expect(page.getByText("The agent reads the documents").filter({visible: true}).first()).toBeVisible()
      await expect(page.getByText("Not measured: the check stopped").filter({visible: true}).first()).toBeVisible()
      await expect(page.getByText("Run of credentialing.licence_reader, ended: a criterion was not met").filter({visible: true}).first()).toBeVisible()

      const tooWide = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)
      expect(tooWide).toBeLessThanOrEqual(0)
    })
  })
}
