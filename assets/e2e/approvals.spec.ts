import {test, expect} from "@playwright/test"
import {signIn} from "./support/sign_in"
import {DEMO_ADMIN, demoPassword} from "./support/demo"

/**
 * /app/approvals on a phone, with tasks waiting, in both languages. A task's row
 * holds its title and six buttons: they wrap, so the page is no wider than the screen.
 *
 * Seed state: the clinic-demo tenant, whose administrator has match candidates to decide.
 */

const PHONE = {width: 390, height: 844}

for (const {locale, approve, waited} of [
  {locale: "en-CA", approve: "Approve", waited: /just now|\d+ (min|h|d) ago/},
  {locale: "fr-CA", approve: "Approuver", waited: /à l’instant|il y a \d+ (min|h|j)/},
]) {
  test.describe(`approvals on a phone, ${locale}`, () => {
    test.use({viewport: PHONE, locale})

    test("the page fits the screen, and says in its language how long a task waited", async ({page}) => {
      await signIn(page, {email: DEMO_ADMIN, password: demoPassword()})
      await page.goto("/app/approvals")

      const task = page.locator("#ash-a2ui-surface [data-a2ui-row-id]").first()
      await expect(task).toBeVisible({timeout: 30_000})
      await expect(task).toContainText(waited)

      const button = task.getByRole("button", {name: approve, exact: true})
      await expect(button).toBeVisible()

      const width = () => page.evaluate(() => document.documentElement.scrollWidth)
      expect(await width(), "the page is wider than the screen").toBeLessThanOrEqual(PHONE.width)

      // Every button of the row is on the screen, not cut off by something that hides the rest.
      for (const each of await task.getByRole("button").all()) {
        const box = await each.boundingBox()
        if (box) expect(box.x + box.width).toBeLessThanOrEqual(PHONE.width)
      }

      // A step is often named after an action, which is one long word.
      await task.getByText("Steward decision").first().evaluate((cell) => {
        cell.textContent = "Credential.activate_credential_for_everyone"
      })
      // A row is measured again before the next frame is drawn, so wait until one was.
      await page.evaluate(() => new Promise((drawn) => requestAnimationFrame(() => requestAnimationFrame(drawn))))
      expect(await width(), "a long word widens the page").toBeLessThanOrEqual(PHONE.width)
    })
  })
}
