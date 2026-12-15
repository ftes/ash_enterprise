import {test, expect} from "@playwright/test"
import type {Page} from "@playwright/test"
import {signIn} from "./support/sign_in"

/**
 * The page header (`CoreComponents.page_header/1`) draws its icon tile's corner and shadow and
 * its title's face and weight from four tokens. Unset by anyone, they are the theme's own
 * values, so no page changes; set on the document, they change the header.
 *
 * Seed state: the seeder's example tenant, whose surfaces draw a header with an icon.
 */

async function header(page: Page) {
  return await page.evaluate(() => {
    const title = document.querySelector("main header h1, header h1") as HTMLElement
    const tile = title.closest("header")!.querySelector("span[aria-hidden=true]") as HTMLElement
    const titleStyle = getComputedStyle(title)
    const tileStyle = getComputedStyle(tile)
    return {
      radius: tileStyle.borderTopLeftRadius,
      shadow: tileStyle.boxShadow,
      font: titleStyle.fontFamily,
      weight: titleStyle.fontWeight,
      bodyWeight: getComputedStyle(document.body).fontWeight,
    }
  })
}

test("the page header's tile and title come from tokens, the theme's own by default", async ({page}) => {
  await signIn(page)
  await page.goto("/app/people", {waitUntil: "networkidle"})
  await page.locator("[data-phx-main].phx-connected").first().waitFor({timeout: 30_000})

  const theme = await header(page)
  expect(theme.radius).toBe("5px")
  expect(theme.shadow).toMatch(/ 2px 2px 0px 0px$/)
  expect(theme.font).toMatch(/^"Archivo Black"/)
  expect(theme.weight).toBe(theme.bodyWeight)

  await page.evaluate(() => {
    const root = document.documentElement.style
    root.setProperty("--page-icon-radius", "0px")
    root.setProperty("--page-icon-shadow", "none")
    root.setProperty("--page-title-font", "serif")
    root.setProperty("--page-title-weight", "800")
  })

  expect(await header(page)).toMatchObject({radius: "0px", shadow: "none", font: "serif", weight: "800"})
})
