defmodule AshEnterpriseWeb.Specs.MdmWorkSurfaceTest do
  use Playwright.Case, async: true
  import AshEnterpriseWeb.Specs.Helpers
  alias AshEnterpriseWeb.Specs.AxeBuilder

  setup %{page: page} do
    sign_in(page)
    Page.goto!(page, "/app/mdm")
    grid = Page.locator(page, "ash-admin-data-grid")
    Expect.to_be_visible!(grid, timeout: 30_000)

    results =
      page
      |> AxeBuilder.new()
      |> AxeBuilder.with_tags(~w(wcag2a wcag2aa wcag21aa best-practice))
      |> AxeBuilder.analyze!()

    assert Enum.filter(results["violations"], &(&1["impact"] in ["serious", "critical"])) == []
    [grid: grid]
  end

  @tag Test.use(viewport: %{width: 1440, height: 900})
  test "the accessible desktop grid fits without clipping", %{grid: grid} do
    assert Locator.evaluate!(
             grid,
             "el => { const r = el.getBoundingClientRect(); return r.left >= -1 && r.right <= innerWidth + 1 }"
           )
  end

  @tag Test.use(viewport: %{width: 390, height: 844})
  test "the accessible phone layout shows three tabs", %{page: page} do
    Expect.to_have_count!(
      Page.locator(page, "ash-admin-split-view [role=tablist] button[role=tab]"),
      3
    )
  end
end
