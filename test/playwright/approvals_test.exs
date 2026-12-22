defmodule AshEnterpriseWeb.Specs.ApprovalsTest do
  use Playwright.Case, async: true, viewport: %{width: 390, height: 844}
  import AshEnterpriseWeb.Specs.Helpers

  for {locale, approve, waited} <- [
        {"en-CA", "Approve", ~r/just now|\d+ (min|h|d) ago/},
        {"fr-CA", "Approuver", ~r/à l’instant|il y a \d+ (min|h|j)/}
      ] do
    @tag Test.use(locale: locale)
    test "a task fits a phone and shows its waiting time in #{locale}", %{page: page} do
      sign_in(page, demo_user())
      Page.goto!(page, "/app/approvals")
      task = page |> Page.locator("#ash-a2ui-surface [data-a2ui-row-id]") |> Locator.first()
      Expect.to_be_visible!(task, timeout: 30_000)
      Expect.to_contain_text!(task, unquote(Macro.escape(waited)))

      Expect.to_be_visible!(
        Locator.get_by_role(task, :button, name: unquote(approve), exact: true)
      )

      assert Page.evaluate!(page, "document.documentElement.scrollWidth") <= 390

      for button <- Locator.all!(Locator.get_by_role(task, :button)),
          box = Locator.bounding_box!(button) do
        assert box.x + box.width <= 390
      end

      task
      |> Locator.get_by_text("Steward decision")
      |> Locator.first()
      |> Locator.evaluate!(
        "cell => cell.textContent = 'Credential.activate_credential_for_everyone'"
      )

      Page.evaluate!(
        page,
        "() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))"
      )

      assert Page.evaluate!(page, "document.documentElement.scrollWidth") <= 390
    end
  end
end
