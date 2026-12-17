defmodule AshEnterpriseWeb.Specs.MissionsTest do
  use Playwright.Case, async: true
  import AshEnterpriseWeb.Specs.Helpers

  for width <- [1440, 390] do
    @tag Test.use(viewport: %{width: width, height: 844})
    test "a mission shows met, unmet and unknown criteria at #{width}px", %{page: page} do
      sign_in(page, demo_user())
      Page.goto!(page, "/app/missions")

      page
      |> Page.locator("tr, li")
      |> Locator.filter(visible: true, has_text: "Record what a licence says")
      |> Locator.get_by_role(:link, name: "Open")
      |> Locator.click!()

      Page.wait_for_url!(page, ~r"/app/missions/[0-9a-f-]{36}$")

      for text <- [
            "1 of 3 criteria met, 1 not met, 1 not known",
            "The agent reads the documents",
            "Not measured: the check stopped",
            "Run of Licence reader, ended: a criterion was not met"
          ] do
        page
        |> Page.get_by_text(text)
        |> Locator.filter(visible: true)
        |> Locator.first()
        |> Expect.to_be_visible!()
      end

      assert Page.evaluate!(page, "document.documentElement.scrollWidth <= innerWidth")
    end
  end
end
