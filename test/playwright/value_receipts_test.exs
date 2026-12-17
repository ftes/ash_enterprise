defmodule AshEnterpriseWeb.Specs.ValueReceiptsTest do
  use Playwright.Case, async: true
  import AshEnterpriseWeb.Specs.Helpers

  setup %{page: page} do
    sign_in(page, demo_user("mdm-why-steward@example.com"))
    [receipt: Page.get_by_role(page, :dialog, name: "Where this came from")]
  end

  defp open_name(page, select?) do
    Page.goto!(page, "/app/mdm")

    if select? do
      page
      |> Page.get_by_role(:button, name: "Select candidate")
      |> Locator.first()
      |> Locator.click!()
    end

    page
    |> Page.locator("a[href^='/app/r/mdm_golden/']:visible")
    |> Locator.first()
    |> Locator.click!()

    Page.wait_for_url!(page, ~r"/app/mdm/golden\?")
    button = Page.get_by_role(page, :button, name: "Receipt for Name")
    Locator.focus!(button)
    Keyboard.press!(Page.keyboard(page), "Enter")
    button
  end

  test "Enter opens a receipt and Escape returns focus", %{page: page, receipt: receipt} do
    button = open_name(page, true)
    Expect.to_be_visible!(receipt)
    receipt |> Locator.get_by_role(:listitem) |> Locator.first() |> Expect.to_be_visible!()

    Page.wait_for_function!(page, ~S"""
    () => /\/id\/person\/[0-9a-f-]{36}#name$/.test(new URL(location.href).searchParams.get("ctx[receipt]"))
    """)

    Page.wait_for_function!(page, """
    () => {
      for (let el = document.activeElement; el; el = el.shadowRoot?.activeElement) {
        if (el.closest("ash-admin-receipt-drawer")) return true
      }
      return false
    }
    """)

    Keyboard.press!(Page.keyboard(page), "Escape")
    Expect.to_be_hidden!(receipt)

    Page.wait_for_function!(
      page,
      "() => !new URL(location.href).searchParams.has('ctx[receipt]')"
    )

    Expect.to_be_focused!(button)
  end

  test "the score address opens the same receipt on the Why page", %{page: page, receipt: receipt} do
    Page.goto!(page, "/app/mdm")

    page
    |> Page.get_by_role(:button, name: ~r/^Receipt for /)
    |> Locator.first()
    |> Locator.click!()

    Expect.to_be_visible!(receipt)

    value =
      page
      |> Page.wait_for_function!("() => new URL(location.href).searchParams.get('ctx[receipt]')")
      |> Playwright.JSHandle.json_value!()

    assert value =~ "/id/match_candidate/"
    items = Locator.get_by_role(receipt, :listitem)
    Expect.to_be_visible!(Locator.first(items))
    said = Locator.all_inner_texts!(items)
    assert said != []

    for path <- ["/app/mdm", "/app/why"] do
      Page.goto!(page, "#{path}?ctx[receipt]=#{URI.encode_www_form(value)}")
      Expect.to_be_visible!(receipt)
      Expect.to_have_text!(items, said, use_inner_text: true)
    end
  end

  test "invalid and missing addresses disclose nothing", %{page: page, receipt: receipt} do
    id = "00000000-0000-4000-8000-000000000000"
    base = Page.evaluate!(page, "location.origin")

    for value <- ["#{base}/id/person/#{id}#name", "#{base}/id/finding/#{id}#status", "x"] do
      Page.goto!(page, "/app/why?ctx[receipt]=#{URI.encode_www_form(value)}")
      Expect.to_contain_text!(receipt, "Nothing to show for this address")
    end
  end

  @tag Test.use(viewport: %{width: 390, height: 844})
  test "a receipt opened from the keyboard fits a phone", %{page: page, receipt: receipt} do
    button = open_name(page, false)
    Expect.to_be_visible!(receipt)
    box = Locator.bounding_box!(receipt)
    assert box.x >= 0 and box.x + box.width <= 390
    assert Page.evaluate!(page, "document.documentElement.scrollWidth") <= 390
    Keyboard.press!(Page.keyboard(page), "Escape")
    Expect.to_be_hidden!(receipt)
    Expect.to_be_focused!(button)
  end
end
