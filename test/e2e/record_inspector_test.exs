defmodule AshEnterpriseWeb.E2E.RecordInspectorTest do
  @moduledoc """
  Every record-inspector surface (ADR 0091) proven in a browser: the layout
  draws as `list | record` (the steward's `queue | record | evidence`), the
  list is a compact grid (`display :compact`), a selection reaches the
  address and the record pane, and at phone width the surface rests on its
  list tab, moves to the record on selection, and returns.
  """

  use AshBrowserTests.Case, async: false

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  @phone %{width: 390, height: 844}

  # One entry per declared record inspector: the path, the column tabs in
  # order, and the tab whose panel holds the list's dataGrid. The steward
  # keeps its three-column review shape; the other eleven are `directory`.
  @inspectors [
    {"/app/users", ["list", "record"], "list"},
    {"/app/acknowledgements", ["list", "record"], "list"},
    {"/app/audit", ["list", "record"], "list"},
    {"/app/business-units", ["list", "record"], "list"},
    {"/app/compliance/catalogs", ["list", "record"], "list"},
    {"/app/credentialing", ["list", "record"], "list"},
    {"/app/mdm/match-rules", ["list", "record"], "list"},
    {"/app/mdm", ["queue", "record", "evidence"], "queue"},
    {"/app/teams", ["list", "record"], "list"},
    {"/app/judgments/question-proposals", ["list", "record"], "list"},
    {"/app/webhook-deliveries", ["list", "record"], "list"},
    {"/app/webhook-endpoints", ["list", "record"], "list"}
  ]

  defp eval_js(conn, expression) do
    # The surface hydrates after the LiveView connects, so the probe retries
    # until it stops answering {error: ...} — one pass per 450ms, ~20s. A
    # settled answer returns at once: a probe that arms a click must not
    # re-run.
    wrapped = """
    (async () => {
      const run = () => (#{expression})
      for (let i = 0; i < 44; i++) {
        const answer = await run()
        if (answer && !answer.error) return answer
        await new Promise((done) => setTimeout(done, 450))
      }
      return await run()
    })()
    """

    atomize(Fluffy.Playwright.evaluate(conn, wrapped))
  end

  defp atomize(%{} = map),
    do: Map.new(map, fn {k, v} -> {atomize_key(k), atomize(v)} end)

  defp atomize(list) when is_list(list), do: Enum.map(list, &atomize/1)
  defp atomize(other), do: other

  defp atomize_key(k) do
    String.to_existing_atom(k)
  rescue
    ArgumentError -> k
  end

  # The probes all walk composed shadow roots the same way.
  @deep """
    const deep = (root, selector) => {
      const found = root.querySelector(selector)
      if (found) return found
      for (const node of root.querySelectorAll("*")) {
        const inner = node.shadowRoot && deep(node.shadowRoot, selector)
        if (inner) return inner
      }
      return null
    }
  """

  for {path, panels, list_tab} <- @inspectors do
    @path path
    @panels panels
    @list_tab list_tab
    @tag browser_context_opts: [viewport: %{width: 1440, height: 900}]
    test "#{path} draws the record inspector with a compact list", context do
      admin = DailyFixtures.tenant!()

      conn =
        context.conn
        |> Login.as(admin)
        |> visit(@path)

      answer =
        eval_js(
          conn,
          """
          (() => {
            #{@deep}
            const split = deep(document, "ash-admin-split-view")
            if (!split) return {error: "no split view"}
            const root = split.shadowRoot ?? split
            const drawn = [...root.querySelectorAll("[data-a2ui-tabpanel]")].map((panel) =>
              panel.getAttribute("data-a2ui-tabpanel")
            )
            const listPanel = root.querySelector(`[data-a2ui-tabpanel='#{@list_tab}']`)
            if (!listPanel) return {error: "no list panel"}
            const grid = deep(listPanel, "ash-admin-data-grid")
            if (!grid) return {error: "no data grid in the list panel"}
            return {panels: drawn, compact: grid.getAttribute("data-grid-layout")}
          })()
          """
        )

      assert %{panels: drawn_panels, compact: "compact"} = answer
      assert drawn_panels == @panels
    end
  end

  test "selecting a users row reaches the address, the record and the row mark", context do
    admin = DailyFixtures.tenant!()
    DailyFixtures.member!(admin, "Row One", [])

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/users")

    # The users surface rewrites the whole address on a selection
    # (`query_in_url`): the click is armed but the evaluation resolves
    # first, because the navigation tears down the execution context.
    answer =
      eval_js(
        conn,
        """
        (() => {
          #{@deep}
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          const root = split.shadowRoot ?? split
          const listPanel = root.querySelector("[data-a2ui-tabpanel='list']")
          const grid = listPanel && deep(listPanel, "ash-admin-data-grid")
          if (!grid) return {error: "no data grid in the list panel"}
          const gridRoot = grid.renderRoot ?? grid
          const row = gridRoot.querySelector("tbody tr")
          if (!row) return {error: "no user rows"}
          const emailCell = row.querySelector("[data-a2ui-column='email']")
          const control = row.querySelector('[data-a2ui-action="context_select"] button')
          if (!control) return {error: "no select control"}
          const email = emailCell ? emailCell.textContent.trim() : null
          setTimeout(() => control.click(), 30)
          return {armed: true, email}
        })()
        """
      )

    assert %{armed: true, email: email} = answer
    assert is_binary(email) and email != ""

    Process.sleep(1_500)

    answer =
      eval_js(
        conn,
        """
        (() => {
          #{@deep}
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          const root = split.shadowRoot ?? split
          const recordPanel = root.querySelector("[data-a2ui-tabpanel='record']")
          const grid = deep(document, "ash-admin-data-grid")
          if (!grid) return {error: "no data grid"}
          const gridRoot = grid.renderRoot ?? grid
          const row = gridRoot.querySelector("tbody tr.is-current")
          const panels = [...root.querySelectorAll("[data-a2ui-tabpanel]")].map((panel) =>
            panel.getAttribute("data-a2ui-tabpanel")
          )
          return {
            panels,
            address: String(location.search),
            current: row ? row.getAttribute("aria-current") : null,
            recordText: recordPanel ? recordPanel.textContent : "",
          }
        })()
        """
      )

    assert %{
             panels: ["list", "record"],
             address: address,
             current: "true",
             recordText: record_text
           } = answer

    assert address =~ ~r/ctx(\[|%5B)user(\]|%5D)=/
    assert record_text =~ email

    # Visiting the selection's address again keeps it: the record shows.
    encoded =
      address |> String.trim_leading("?") |> URI.encode_www_form() |> String.replace("%3D", "=")

    conn = visit(conn, "/app/users?" <> encoded)

    answer =
      eval_js(
        conn,
        """
        (() => {
          #{@deep}
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          const root = split.shadowRoot ?? split
          const recordPanel = root.querySelector("[data-a2ui-tabpanel='record']")
          const grid = deep(document, "ash-admin-data-grid")
          const gridRoot = grid.renderRoot ?? grid
          const row = gridRoot.querySelector("tbody tr.is-current")
          return {
            recordText: recordPanel ? recordPanel.textContent : "",
            current: row ? row.getAttribute("aria-current") : null,
          }
        })()
        """
      )

    assert %{recordText: record_text, current: "true"} = answer
    assert record_text =~ email
  end

  @tag browser_context_opts: [viewport: @phone]
  test "users at phone width rests on List, moves to Record on selection, returns", context do
    admin = DailyFixtures.tenant!()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/users")

    # Read-only probe: cards take the phone window. The selection click is
    # armed but not awaited — the users surface rewrites the whole address
    # (`query_in_url`) and tears down the evaluation context.
    answer =
      eval_js(
        conn,
        """
        (() => {
          #{@deep}
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          if (split.getAttribute("data-active") !== "list") {
            return {error: "does not rest on the list", active: split.getAttribute("data-active")}
          }
          const root = split.shadowRoot ?? split
          const grid = deep(document, "ash-admin-data-grid")
          if (!grid) return {error: "no data grid"}
          const gridRoot = grid.renderRoot ?? grid
          const frame = gridRoot.querySelector(".grid-frame")
          const cards = gridRoot.querySelector(".grid-cards")
          if (!frame || !cards) return {error: "no frame or cards"}
          const cardsShown =
            getComputedStyle(cards).display !== "none" && cards.offsetParent !== null
          const frameHidden =
            getComputedStyle(frame).display === "none" || frame.offsetParent === null
          if (!cardsShown || !frameHidden) {
            return {error: "cards did not take the phone window"}
          }
          const card = cards.querySelector(".card")
          const control = card && card.querySelector('[data-a2ui-action="context_select"] button')
          if (!control) return {error: "no select control"}
          setTimeout(() => control.click(), 30)
          return {armed: true}
        })()
        """
      )

    assert %{armed: true} = answer

    Process.sleep(1_500)

    answer =
      eval_js(
        conn,
        """
        (async () => {
          #{@deep}
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          const root = split.shadowRoot ?? split
          if (split.getAttribute("data-active") !== "record") {
            return {error: "selection did not open the record", active: split.getAttribute("data-active")}
          }
          const recordPanel = root.querySelector("[data-a2ui-tabpanel='record']")
          const focused = document.activeElement
          const focusedInside =
            recordPanel && (focused === recordPanel || recordPanel.contains(focused))
          const listTab = root.querySelector("button[data-a2ui-tab='list']")
          if (!listTab) return {error: "no list tab"}
          listTab.click()
          await new Promise((done) => setTimeout(done, 400))
          return {
            focusedInside,
            afterReturn: {active: split.getAttribute("data-active")},
          }
        })()
        """
      )

    assert %{focusedInside: true, afterReturn: %{active: "list"}} = answer
  end
end
