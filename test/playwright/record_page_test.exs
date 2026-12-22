defmodule AshEnterpriseWeb.Specs.RecordPageTest do
  use Playwright.Case, async: true
  import AshEnterpriseWeb.Specs.Helpers

  defp open_first(page, type) do
    sign_in(page, legacy_admin())
    Page.goto!(page, "/app/explore?type=#{type}")
    page |> Page.locator("a[href*='/app/r/']:visible") |> Locator.first() |> Locator.click!()
    Page.wait_for_url!(page, ~r"/app/r/")
    page |> Page.get_by_text("Created on") |> Locator.first() |> Expect.to_be_visible!()
  end

  for width <- [1440, 390] do
    @tag Test.use(viewport: %{width: width, height: 844})
    test "a legacy user has a record page at #{width}px", %{page: page} do
      open_first(page, "AshEnterprise.Legacy.User")
      heading = Page.get_by_role(page, :heading, level: 1)
      Expect.to_be_visible!(heading)
      Expect.not_to_have_text!(heading, "User")
      Expect.to_contain_text!(Page.locator(page, "[data-a2ui-eyebrow]"), ~r/^User \(/)
      page |> Page.get_by_text("@corp.example") |> Locator.first() |> Expect.to_be_visible!()
      assert Page.evaluate!(page, "document.documentElement.scrollWidth <= innerWidth")
    end

    @tag Test.use(viewport: %{width: width, height: 844})
    test "a role links to its privileges at #{width}px", %{page: page} do
      open_first(page, "AshEnterprise.Security.Role")
      page |> Page.get_by_text("Role privileges") |> Locator.first() |> Expect.to_be_visible!()
      assert Page.evaluate!(page, "document.documentElement.scrollWidth <= innerWidth")
      from = Page.url(page)

      page
      |> Page.locator("a[href*='/app/r/AshEnterprise.Security.RolePrivilege/']:visible")
      |> Locator.first()
      |> Locator.click!()

      Page.wait_for_url!(page, &(URI.to_string(&1) != from))
      page |> Page.get_by_text("Created on") |> Locator.first() |> Expect.to_be_visible!()
      assert Page.evaluate!(page, "document.documentElement.scrollWidth <= innerWidth")
    end
  end
end
