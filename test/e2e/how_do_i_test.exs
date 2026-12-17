defmodule AshEnterpriseWeb.E2E.HowDoITest do
  @moduledoc """
  The launcher's "How do I…" line (`AshEnterpriseWeb.LauncherLive`) at phone width,
  as a member with no grants sees it: under the users card, on screen, inside the
  page, and opening the guide it names.
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  defp member do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Reader", [])
  end

  # Where the line is drawn, and whether the page scrolls sideways.
  defp line(conn) do
    eval_js(conn, """
    (() => {
      const line = document.getElementById("launch-users-how")
      const box = line.getBoundingClientRect()
      const style = getComputedStyle(line)
      return {
        left: box.left, right: box.right, width: box.width, height: box.height,
        shown: style.display !== "none" && style.visibility !== "hidden" && Number(style.opacity) > 0,
        page: document.documentElement.clientWidth,
        scroll: document.documentElement.scrollWidth
      }
    })()
    """)
  end

  defp eval_js(conn, expression) do
    Fluffy.Playwright.evaluate(conn, expression)
  end

  @tag browser_context_opts: [viewport: %{width: 390, height: 844}]
  test "at phone width, the users card's line is on screen and opens the guide", %{conn: conn} do
    conn =
      conn
      |> Login.as(member())
      |> visit("/app")
      |> assert_has(
        by_css("#launch-users-how")
        |> filter(has_text: "How do I…")
      )

    line = line(conn)

    assert line["page"] == 390
    assert line["shown"]
    assert line["width"] > 0 and line["height"] > 0
    assert line["left"] >= 0 and line["right"] <= 390
    assert line["scroll"] <= 390

    conn
    |> click(
      by_css("#launch-users-how-guide_revoke_a_leavers_access")
      |> filter(has_text: "Revoke a leaver's access")
    )
    |> Fluffy.Assert.assert(page_path("/app/guide/revoke_a_leavers_access"))
  end

  test "the palette's Show me, on users, plays the guide's tour on the page", %{conn: conn} do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Leaver", [])

    conn
    |> Login.as(admin)
    |> visit("/app/users")
    |> assert_deep("[data-a2ui-action=deactivate]", timeout: 15_000)
    |> press(by_css("body"), "Control+p")
    |> assert_has(
      by_css("#a2ui-shell-here")
      |> filter(has_text: "How do I…")
    )
    |> click(
      by_css("#a2ui-shell-list [role=option]")
      |> filter(has_text: "Show me: Revoke a leaver's access")
    )
    |> assert_has(
      by_css(".driver-popover")
      |> filter(has_text: "Open Users and find the person who is leaving.")
    )
  end
end
