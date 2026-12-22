defmodule AshEnterpriseWeb.E2E.ChartAndTableContractTest do
  @moduledoc """
  The `:chart` component (ADR 0093) and the table interaction contract
  (ADR 0095) on the surfaces the dogfood runs:

    * `/app/today` shows the pulse chart as a `figure` with an accessible
      name, its captioned data table (kept for assistive technology), and,
      once the engine has loaded, the plot's `svg`;
    * `/app/users` rows are 32px tall by default and no row holds more than
      one filled button (contract rows 4 and 7).
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  defp eval_js(conn, expression) do
    # The surface hydrates after the LiveView connects, so the probe retries
    # until it stops answering {error: ...} — one pass per 250ms, ten seconds.
    wrapped = """
    (async () => {
      const run = () => (#{expression})
      for (let i = 0; i < 40; i++) {
        const answer = await run()
        if (answer && !answer.error && answer.rows !== 0) return answer
        await new Promise((done) => setTimeout(done, 250))
      }
      return await run()
    })()
    """

    atomize(Fluffy.Playwright.evaluate(conn, wrapped))
  end

  defp atomize(%{} = map),
    do: Map.new(map, fn {k, v} -> {String.to_existing_atom(k), atomize(v)} end)

  defp atomize(list) when is_list(list), do: Enum.map(list, &atomize/1)
  defp atomize(other), do: other

  test "the pulse chart renders its figure, captioned table and svg", context do
    admin = DailyFixtures.tenant!()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/today")

    # Run the chart's action once so the plot has points to draw, by
    # pressing the chart's Run button; then read the figure.
    # The pulse chart declares no params, so it runs on arrival (like the
    # report beside it): no Run button exists, the figure draws itself.

    answer =
      eval_js(
        conn,
        """
        (async () => {
          const deep = (root, selector) => {
            const found = root.querySelector(selector)
            if (found) return found
            for (const node of root.querySelectorAll("*")) {
              const inner = node.shadowRoot && deep(node.shadowRoot, selector)
              if (inner) return inner
            }
            return null
          }
          for (let i = 0; i < 40; i++) {
            const chart = deep(document, "ash-admin-chart")
            const figure = chart && deep(chart, "figure[role='img']")
            if (figure) {
              const table = chart && deep(chart, "table")
              const svg = chart && deep(chart, "svg")
              const label = figure.getAttribute("aria-label") || ""
              if (svg) {
                return {label: label.slice(0, 60), caption: figure.querySelector("figcaption")?.textContent ?? "", table: !!table, tableCaption: table?.querySelector("caption")?.textContent ?? "", svg: true}
              }
            }
            await new Promise((done) => setTimeout(done, 250))
          }
          const figure = deep(document, "ash-admin-chart") && deep(document, "figure[role='img']")
          return {label: figure?.getAttribute("aria-label")?.slice(0, 60) ?? "no figure", svg: false}
        })()
        """
      )

    assert answer.svg, "the chart's svg never drew (answer: #{inspect(answer)})"
    assert answer.label =~ "Pulse"
    assert answer.table, "the captioned data table is in the DOM"
    assert answer.tableCaption != ""
  end

  test "users rows are 32px by default with at most one filled button each", context do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Row One", [])
    DailyFixtures.member!(admin, "Row Two", [])

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/users")

    answer =
      eval_js(
        conn,
        """
        (() => {
          const deep = (root, selector) => {
            const found = root.querySelector(selector)
            if (found) return found
            for (const node of root.querySelectorAll("*")) {
              const inner = node.shadowRoot && deep(node.shadowRoot, selector)
              if (inner) return inner
            }
            return null
          }
          const grid = deep(document, "ash-admin-data-grid")
          if (!grid) return {error: "no grid"}
          const root = grid.shadowRoot ?? grid
          const rows = [...root.querySelectorAll("[data-a2ui-row-id]")]
          const filled = rows.map((row) => row.querySelectorAll(".am-btn-primary, .am-btn-destructive").length)
          const heights = rows.map((row) => Math.round(row.getBoundingClientRect().height))
          return {
            rows: rows.length,
            maxFilled: filled.length ? Math.max(...filled) : null,
            maxHeight: heights.length ? Math.max(...heights) : null,
            token: getComputedStyle(root.host ?? grid).getPropertyValue("--ash-admin-grid-row-size"),
          }
        })()
        """
      )

    assert answer.rows >= 2
    assert answer.maxFilled <= 1, "a row draws more than one filled button"

    assert answer.maxHeight <= 32 + 2,
           "rows are denser than the 32px default (#{answer.maxHeight}px)"
  end

  # Contract row 9 (a row whose every action is hidden shows the reserved
  # reason) is pinned where its data lives: the package's row-actions suite
  # drives _row_actions_reason from the per-row visibility; neither users
  # state here hides both of a row's actions, so the host has no fixture.
end
