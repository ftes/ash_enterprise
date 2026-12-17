defmodule AshEnterpriseWeb.E2E.SurfaceExtensionSkinTest do
  @moduledoc """
  An extension's skin in a real browser (`AshEnterprise.Surfaces.Extension`): live
  navigation into its pages and out of them loads the page again, so `data-skin` and the
  default theme arrive with it and leave with it, and the default is never stored as the
  person's choice.
  """

  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Anchors
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  setup %{conn: conn} do
    lead =
      DailyFixtures.tenant!(email: "field-#{System.unique_integer([:positive])}@example.test")

    %{conn: Login.as(conn, lead)}
  end

  # What <html> says, what is stored, and whether this is still the page `mark/1` marked.
  defp page(conn) do
    eval_js(conn, """
    ({
      skin: document.documentElement.getAttribute("data-skin"),
      theme: document.documentElement.getAttribute("data-theme"),
      source: document.documentElement.getAttribute("data-theme-source"),
      stored: localStorage.getItem("phx:theme"),
      marked: window.__marked === true
    })
    """)
  end

  defp mark(conn) do
    eval_js(conn, "window.__marked = true")
    conn
  end

  defp eval_js(conn, expression) do
    Fluffy.Playwright.evaluate(conn, expression)
  end

  defp enter(conn) do
    conn
    |> click(by_css("#launch-field_board"))
    |> Fluffy.Assert.assert(page_path("/field/board"))
    |> assert_has(by_css("#field-page"))
    |> assert_connected()
  end

  defp leave(conn) do
    conn
    |> click(by_css("#field-leave"))
    |> Fluffy.Assert.assert(page_path("/app"))
    |> assert_has(by_css("#launch-field_board"))
    |> assert_connected()
  end

  test "comes and goes with the extension's pages, in both directions", %{conn: conn} do
    conn = conn |> visit("/app")

    own = %{
      "skin" => :null,
      "theme" => "dark",
      "source" => "default",
      "stored" => :null,
      "marked" => false
    }

    assert page(conn) == own

    conn = conn |> mark() |> enter()
    skinned = %{own | "skin" => "field", "theme" => "light"}
    assert page(conn) == skinned

    # Between two of its own pages the document, and so the skin, stays.
    conn =
      conn
      |> mark()
      |> click(by_css("#field-teams"))
      |> Fluffy.Assert.assert(page_path("/field/teams"))
      |> assert_connected()

    assert page(conn) == %{skinned | "marked" => true}

    # The browser's own Back out of the extension and into it again.
    conn = conn |> visit("/field/board") |> mark() |> leave()
    assert page(conn) == own

    conn = Anchors.back(conn)

    conn =
      conn
      |> Fluffy.Assert.assert(page_path("/field/board"))
      |> assert_has(by_css("#field-page"))
      |> assert_connected()

    assert %{"skin" => "field", "theme" => "light", "stored" => :null} = page(conn)
  end

  test "the skin's default theme is there before the page has a body, and nothing else was", %{
    conn: conn
  } do
    # Every theme <html> is given, with whether the page had a body or had painted by then.
    {:ok, _} =
      Playwright.BrowserContext.add_init_script(
        Fluffy.unwrap_and_return(conn, &Playwright.Page.context/1),
        """
        window.__themes = []
        new MutationObserver(() => window.__themes.push({
          theme: document.documentElement.getAttribute("data-theme"),
          body: document.body !== null,
          painted: performance.getEntriesByType("paint").length > 0
        })).observe(document, {subtree: true, attributes: true, attributeFilter: ["data-theme"]})
        """
      )

    for {path, theme} <- [{"/field/board", "light"}, {"/app", "dark"}] do
      conn = conn |> visit(path)

      assert eval_js(conn, "window.__themes") ==
               [%{"theme" => theme, "body" => false, "painted" => false}]
    end
  end

  test "the chosen theme's icon takes the ink of the accent it stands on", %{conn: conn} do
    conn = conn |> visit("/field/board")

    # A skin whose accent is dark in light, with light ink on it.
    eval_js(conn, """
    document.head.appendChild(Object.assign(document.createElement("style"), {textContent:
      ':root[data-skin="field"][data-theme="light"] ' +
      "{ --main: rgb(31, 52, 81); --main-foreground: rgb(255, 250, 240); }"
    }))
    """)

    for theme <- ~w(light system) do
      conn = Fluffy.unwrap(conn, &Playwright.Page.click!(&1, "button[data-phx-theme=#{theme}]"))

      # The browser's preference is light, so "system" is the light palette too.
      assert %{"skin" => "field", "theme" => "light"} = page(conn)

      assert eval_js(conn, """
             (() => {
               const button = document.querySelector("button[data-phx-theme=#{theme}]")
               const thumb = button.parentElement.querySelector(":scope > div")
               return [getComputedStyle(button).color, getComputedStyle(thumb).backgroundColor]
             })()
             """) == ["rgb(255, 250, 240)", "rgb(31, 52, 81)"]
    end
  end

  test "a person's own choice wins over the skin's default, and clearing it restores it",
       %{conn: conn} do
    conn = conn |> visit("/app")
    conn = Fluffy.unwrap(conn, &Playwright.Page.click!(&1, "button[data-phx-theme=dark]"))
    assert %{"stored" => "dark", "source" => "user"} = page(conn)

    conn = enter(conn)

    assert %{"skin" => "field", "theme" => "dark", "source" => "user", "stored" => "dark"} =
             page(conn)

    # Another tab clears the choice, then makes one.
    storage = fn value ->
      eval_js(conn, """
      window.dispatchEvent(new StorageEvent("storage", {key: "phx:theme", newValue: #{value}}))
      """)
    end

    storage.("null")
    assert %{"theme" => "light", "source" => "default"} = page(conn)
    storage.(~s("dark"))
    assert %{"theme" => "dark", "source" => "user"} = page(conn)

    conn = leave(conn)
    assert %{"skin" => :null, "theme" => "dark", "source" => "user"} = page(conn)
  end
end
