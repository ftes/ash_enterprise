defmodule AshEnterpriseWeb.E2E.GuideTest do
  @moduledoc """
  The in-app guide (`AshEnterpriseWeb.GuideLive`) as a member with no grants sees
  it: opened from the shell's `/guide <journey>`, it shows the approved run's
  numbered steps and loaded figures that fit the page, in English and French, on a
  desktop and at phone width. A message the browser cannot apply shows an error,
  never a blank surface.

  Assertions are on content (text, a decoded image), never on the surface element
  being present: an `a2ui-surface` that applied nothing is still there.
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  @path "/app/guide/revoke_a_leavers_access"

  defp member do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Reader", [])
  end

  # An administrator, and a second person on the users page whose row has Deactivate.
  defp administrator do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Leaver", [])
    admin
  end

  defp open_guide(conn, line \\ "/guide revoke_a_leavers_access") do
    conn
    |> Login.as(member())
    |> visit("/app")
    |> press(by_css("body"), "Control+p")
    |> assert_has(by_css("#a2ui-shell-form"))
    |> fill(by_css("#a2ui-shell-form input"), line)
    |> press(by_css("#a2ui-shell-form input"), "Enter")
    |> Fluffy.Assert.assert(page_path(@path))
    |> assert_connected()
  end

  # What the page shows: the ordered lists' numbering, each image's state and size,
  # and whether the page scrolls sideways.
  defp layout(conn) do
    eval_js(conn, """
    (() => {
      #{AshBrowserTests.Browser.walker()}
      const lists = deep(document, "ol").map((ol) => ({
        start: ol.start,
        values: [...ol.children].map((li) => li.value),
        style: getComputedStyle(ol).listStyleType,
        item: ol.querySelector("li") && getComputedStyle(ol.querySelector("li")).display
      }))
      const images = deep(document, "img").filter((img) => img.src.includes("/app/guide/figures/")).map((img) => ({
        loaded: img.complete && img.naturalWidth > 0,
        natural: img.naturalWidth,
        column: (img.getRootNode().host || img.parentElement).getBoundingClientRect().width,
        width: img.getBoundingClientRect().width,
        height: img.getBoundingClientRect().height
      }))
      return {lists, images, page: document.documentElement.clientWidth, scroll: document.documentElement.scrollWidth}
    })()
    """)
  end

  defp eval_js(conn, expression) do
    Fluffy.Playwright.evaluate(conn, expression)
  end

  defp assert_guide(conn, texts) do
    conn = assert_deep(conn, "li", text: hd(texts), timeout: 15_000)
    for text <- texts, do: assert_deep(conn, "a2ui-surface *", text: text)

    # Every figure decodes and is drawn, inside the page.
    deadline = System.monotonic_time(:millisecond) + 10_000
    layout = wait_for_images(conn, deadline)

    assert length(layout["images"]) == 4
    for image <- layout["images"], do: assert(image["loaded"] and image["width"] > 0)
    for image <- layout["images"], do: assert(image["width"] <= layout["page"])
    assert layout["scroll"] <= layout["page"]

    # Each is drawn at its own size, scaled down only to fit the column.
    for image <- layout["images"],
        do: assert_in_delta(image["width"], min(image["natural"], image["column"]), 1)

    # The steps are one ordered list that keeps their numbers, and the numbers are drawn.
    assert [%{"start" => 1, "values" => [1, 2, 3, 4], "style" => "decimal"}] = layout["lists"]

    {conn, layout}
  end

  defp wait_for_images(conn, deadline) do
    layout = layout(conn)

    cond do
      layout["images"] != [] and Enum.all?(layout["images"], & &1["loaded"]) ->
        layout

      System.monotonic_time(:millisecond) < deadline ->
        Process.sleep(100)
        wait_for_images(conn, deadline)

      true ->
        flunk("the guide's figures did not load: #{inspect(layout)}")
    end
  end

  test "the shell opens the guide: its numbered steps and loaded figures", %{conn: conn} do
    {_conn, layout} =
      conn
      |> open_guide()
      |> assert_guide([
        "The person who is leaving is still signed in",
        "Open Users and find the person who is leaving.",
        "Choose Deactivate on their row, and confirm.",
        "The next thing they do in the app sends them to sign in.",
        "Their account is inactive"
      ])

    # On a desktop a cropped figure keeps its size: one is narrower than the column.
    assert Enum.any?(layout["images"], &(&1["natural"] < &1["column"]))
  end

  @tag browser_context_opts: [locale: "fr-FR"]
  test "in French", %{conn: conn} do
    conn
    |> open_guide()
    |> assert_deep("#page-header", text: "Révoquer l'accès")
    |> assert_guide([
      "La personne qui s'en va est toujours connectée",
      "Ouvrez Utilisateurs et trouvez la personne qui s'en va.",
      "Choisissez Désactiver sur sa ligne, puis confirmez."
    ])
  end

  @tag browser_context_opts: [viewport: %{width: 390, height: 844}]
  test "at phone width, the figures fit the page", %{conn: conn} do
    conn
    |> Login.as(member())
    |> visit(@path)
    |> assert_guide(["Open Users and find the person who is leaving."])
    |> then(fn {_conn, layout} ->
      # The full-page captures are scaled down to the phone's column.
      assert Enum.any?(layout["images"], &(&1["width"] < &1["natural"]))
      assert layout["page"] == 390
    end)
  end

  # The tour the player draws: its popover, and the element it highlights.
  defp popover(conn, text),
    do:
      assert_has(
        conn,
        by_css(".driver-popover") |> filter(has_text: text),
        timeout: 15_000
      )

  test "Show me opens the surface the steps start on and plays the tour there", %{conn: conn} do
    conn =
      conn
      |> Login.as(administrator())
      |> visit(@path)
      |> assert_deep("li", text: "Open Users", timeout: 15_000)

    eval_js(conn, """
    (() => {
      #{AshBrowserTests.Browser.walker()}
      deep(document, "[data-a2ui-action=show_tour] button")[0].click()
      return true
    })()
    """)

    conn
    |> Fluffy.Assert.assert(
      page_path("/app/users", params: %{"tour" => "revoke_a_leavers_access"})
    )
    |> popover("Open Users and find the person who is leaving.")
    |> click(
      by_css("button.driver-popover-next-btn")
      |> filter(has_text: "Next")
    )
    |> popover("Choose Deactivate on their row, and confirm.")
    |> assert_has(
      by_css(".driver-popover")
      |> filter(has_text: "2 of 2")
    )

    # The tour points at the row's control, and nothing of it is left once it is closed.
    highlighted =
      eval_js(conn, """
      (() => {
        #{AshBrowserTests.Browser.walker()}
        const [el] = deep(document, ".driver-active-element")
        return el ? el.getAttribute("data-a2ui-action") : null
      })()
      """)

    assert highlighted == "deactivate"

    conn
    |> click(
      by_css("button.driver-popover-next-btn")
      |> filter(has_text: "Done")
    )
    |> refute_has(by_css(".driver-popover"))
  end

  @tag browser_context_opts: [locale: "fr-FR"]
  test "in French, Show me and its tour speak French", %{conn: conn} do
    conn
    |> Login.as(member())
    |> visit("/app/guide/revoke_a_leavers_access")
    |> assert_deep("li", text: "Ouvrez Utilisateurs", timeout: 15_000)
    |> then(fn conn ->
      assert_deep(conn, "[data-a2ui-action=show_tour] button", text: "Montrez-moi")
    end)
  end

  test "a message the browser cannot apply shows an error, not a blank surface", %{conn: conn} do
    conn =
      conn
      |> Login.as(member())
      |> visit(@path)
      |> assert_deep("li", text: "Open Users", timeout: 15_000)

    # The guide's own surface, with the version the browser refuses.
    eval_js(conn, """
    (() => {
      const message = {version: "v1.0", createSurface: {surfaceId: "guide-revoke_a_leavers_access-bad",
        catalogId: "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json",
        components: [{id: "root", component: "Text", text: "never shown"}]}}
      window.dispatchEvent(new CustomEvent("phx:a2ui:messages", {detail: {messages: [message]}}))
      return true
    })()
    """)

    conn
    |> assert_deep("[data-a2ui-error][role=alert]", text: "version")
    |> refute_deep("a2ui-surface *", text: "never shown")

    take_browser_failures(conn, ~r/version|VALIDATION/i)
  end
end
