defmodule AshEnterpriseWeb.E2E.PageRailTest do
  @moduledoc """
  The layout's rail and the context band's instant in a real browser
  (`AshEnterpriseWeb.Layouts`): the rail beside the page when there is room, above it on
  a phone, and nothing that makes the page scroll sideways.
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  @at ~U[2025-03-04 05:06:07Z]

  setup %{conn: conn} do
    lead =
      DailyFixtures.tenant!(email: "field-#{System.unique_integer([:positive])}@example.test")

    person = DailyFixtures.person!(lead, "sam.work@example.test", "Sam Work")
    %{conn: Login.as(conn, lead), person: person}
  end

  defp boxes(conn) do
    eval_js(conn, """
    (() => {
      const box = (selector) => document.querySelector(selector).getBoundingClientRect()
      const rail = box("#page-rail"), content = box("#page-rail + div")
      return {
        rail: {right: rail.right, bottom: rail.bottom},
        content: {left: content.left, top: content.top, width: content.width},
        page: document.documentElement.clientWidth,
        scroll: document.documentElement.scrollWidth
      }
    })()
    """)
  end

  defp eval_js(conn, expression) do
    Fluffy.Playwright.evaluate(conn, expression)
  end

  test "the rail is beside the page on a wide screen", %{conn: conn} do
    at = conn |> visit("/field/board") |> boxes()

    assert at["rail"]["right"] <= at["content"]["left"]
    # The page's own width (max-w-2xl), not shrunk to fit its text.
    assert at["content"]["width"] == 672
    assert at["scroll"] == at["page"]
  end

  @tag browser_context_opts: [viewport: %{width: 390, height: 844}]
  test "on a phone the rail is above the page, and the band names the instant", %{
    conn: conn,
    person: person
  } do
    at = conn |> visit("/field/board") |> boxes()

    assert at["rail"]["bottom"] <= at["content"]["top"]
    assert at["scroll"] == at["page"]

    conn =
      conn
      |> visit("/app/time-travel/people/#{person.id}?as_of=#{DateTime.to_iso8601(@at)}")
      |> assert_has(
        by_css("#context-as-of")
        |> filter(has_text: LocalTime.dated(@at))
      )

    assert eval_js(conn, """
           document.getElementById("context-as-of").getBoundingClientRect().right <=
             document.documentElement.clientWidth
           """)
  end
end
