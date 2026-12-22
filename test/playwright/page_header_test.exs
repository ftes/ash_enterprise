defmodule AshEnterpriseWeb.Specs.PageHeaderTest do
  use Playwright.Case, async: true
  import AshEnterpriseWeb.Specs.Helpers

  defp header(page) do
    Page.evaluate!(page, """
    () => {
      const title = document.querySelector("main header h1, header h1")
      const tile = title.closest("header").querySelector("span[aria-hidden=true]")
      const t = getComputedStyle(title), i = getComputedStyle(tile)
      return {radius: i.borderTopLeftRadius, shadow: i.boxShadow, font: t.fontFamily,
              weight: t.fontWeight, bodyWeight: getComputedStyle(document.body).fontWeight}
    }
    """)
  end

  test "header tokens override the theme's tile and title", %{page: page} do
    sign_in(page)
    Page.goto!(page, "/app/people", wait_until: :networkidle)

    page
    |> Page.locator("[data-phx-main].phx-connected")
    |> Locator.first()
    |> Locator.wait_for!(timeout: 30_000)

    theme = header(page)
    assert theme["radius"] == "5px"
    assert theme["shadow"] =~ ~r/ 2px 2px 0px 0px$/
    assert theme["font"] =~ ~r/^"Archivo Black"/
    assert theme["weight"] == theme["bodyWeight"]

    Page.evaluate!(page, """
    () => {
      const root = document.documentElement.style
      root.setProperty("--page-icon-radius", "0px")
      root.setProperty("--page-icon-shadow", "none")
      root.setProperty("--page-title-font", "serif")
      root.setProperty("--page-title-weight", "800")
    }
    """)

    assert %{"radius" => "0px", "shadow" => "none", "font" => "serif", "weight" => "800"} =
             header(page)
  end
end
