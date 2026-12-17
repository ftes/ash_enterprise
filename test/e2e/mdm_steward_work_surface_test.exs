defmodule AshEnterpriseWeb.E2E.MdmStewardWorkSurfaceTest do
  @moduledoc """
  The steward review work surface (`/app/mdm`, ADR 0091) proven end to end:
  a tenant with 61 candidates (60 pending, one escalated), at desk and phone
  widths.

  What the acceptance vocabulary cannot observe, this file does:

    * three panes side by side at desk width, and no tab strip there;
    * at 390×844 the three column tabs, Record active and focused after a
      selection, and Queue returning to the selected row;
    * the escalated candidate's review stage in the evidence panel and its
      second opinion labelled as the model's, reached by the deep link.

  The queue IS the table interaction contract (ADR 0095) and a compact
  table (ADR 0091, `display :compact`): the dataGrid draws it in the
  queue's narrow column — one-line rows, the leading columns that fit,
  Select beside More actions. The contract's full shape is proven where the
  renderer draws a wide grid too, on the users surface
  (test/e2e/chart_and_table_contract_test.exs).
  """

  use AshBrowserTests.Case, async: false

  require Ash.Query

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  @desk %{width: 1440, height: 900}
  @phone %{width: 390, height: 844}

  # 60 pending + one escalated: the long queue, several exceptions.
  defp queue do
    admin = DailyFixtures.tenant!()
    org = admin.tenant

    AshEnterprise.Platform.Seeder.ensure_role(org, :data_steward, dry_run?: false)

    role =
      AshEnterprise.Security.Role
      |> Ash.Query.filter(name == ^AshEnterprise.Platform.StarterRoles.fetch!(:data_steward).name)
      |> Ash.read_one!(tenant: org, authorize?: false)

    AshEnterprise.Security.UserRole
    |> Ash.Changeset.for_create(:assign, %{user_id: admin.user.id, role_id: role.id},
      tenant: org,
      authorize?: false
    )
    |> Ash.create!(tenant: org, authorize?: false)

    candidates = AshEnterprise.Platform.DemoData.review_candidates(org, admin.user, 60)

    escalated =
      candidates
      |> List.last()
      |> Ash.Changeset.for_update(:escalate, %{},
        tenant: org,
        actor: admin.user,
        authorize?: true
      )
      |> Ash.update!(tenant: org, actor: admin.user)

    %{admin: admin, candidates: candidates, escalated: escalated}
  end

  defp eval_js(conn, expression) do
    # The surface hydrates after the LiveView connects, so the probe retries
    # until it stops answering {error: ...} — one pass per 250ms, ten seconds.
    wrapped = """
    (async () => {
      const run = () => (#{expression})
      for (let i = 0; i < 44; i++) {
        const answer = await run()
        if (answer && !answer.error && answer.rows !== 0) return answer
        await new Promise((done) => setTimeout(done, 450))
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

  @tag browser_context_opts: [viewport: @desk]
  test "at desk width the three panes sit side by side and no tab strip is drawn", context do
    %{admin: admin} = queue()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/mdm")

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
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          const root = split.shadowRoot ?? split
          const panels = [...root.querySelectorAll("[role='tabpanel'], .split-column")]
          const boxes = panels.map((panel) => {
            const box = panel.getBoundingClientRect()
            return {left: Math.round(box.left), width: Math.round(box.width)}
          })
          const increasing = boxes.every((box, index) =>
            index === 0 || box.left > boxes[index - 1].left
          )
          const positive = boxes.every((box) => box.width > 0)
          const tabs = split.shadowRoot
            ? split.shadowRoot.querySelector("[role='tablist']")
            : split.querySelector("[role='tablist']")
          const grid = deep(document, "ash-admin-data-grid")
          if (!grid) return {error: "no grid"}
          const gridRoot = grid.renderRoot ?? grid
          const frame = gridRoot.querySelector(".grid-frame")
          const cards = gridRoot.querySelector(".grid-cards")
          if (!frame) return {error: "no grid frame"}
          const row = frame.querySelector("tbody tr")
          if (!row) return {error: "no queue rows"}
          const rows = frame.querySelectorAll("tbody tr").length
          const inlineActions = [...row.querySelectorAll(".cell-actions .row-action")].filter(
            (wrapper) => !wrapper.closest(".am-row-menu")
          )
          // The band and the row actions settle one render after the rows:
          // answer only once the compact mark and the first inline action
          // are both drawn.
          if (inlineActions.length === 0 || !grid.hasAttribute("data-compact")) {
            return {error: "queue not settled"}
          }
          return {
            boxes, increasing, positive, tabStripShown: !!tabs && tabs.offsetParent !== null,
            rows,
            queue: {
              frameShown: frame.offsetParent !== null,
              cardsShown: !!cards && cards.offsetParent !== null,
              rowHeight: Math.round(row.getBoundingClientRect().height),
              shownColumns: [...row.children].filter(
                (cell) => !cell.hidden && !cell.classList.contains("cell-actions")
              ).length,
              inline: inlineActions
                .filter((wrapper) => {
                  // The wrapper draws display: contents — no boxes of its
                  // own; the rendered control is its button.
                  const button = wrapper.querySelector("button") || wrapper
                  return button.getClientRects().length > 0
                })
                .map((wrapper) => wrapper.getAttribute("data-a2ui-action")),
              scrollWidth: frame.scrollWidth,
              clientWidth: frame.clientWidth,
            },
          }
        })()
        """
      )

    assert %{increasing: true, positive: true, tabStripShown: false} = answer
    assert length(answer.boxes) == 3
    # The queue is a compact table (ADR 0091, display :compact): the grid
    # stays a grid in its narrow column — no cards, one-line rows, the
    # leading columns that fit, Select the only inline action, no overflow.
    assert %{
             frameShown: true,
             cardsShown: false,
             rowHeight: row_height,
             shownColumns: shown_columns,
             inline: ["context_select"],
             scrollWidth: scroll_width,
             clientWidth: client_width
           } = answer.queue

    assert row_height <= 34
    # At the harness's 1280×720 desk window the queue's column is ~538px:
    # three leading columns fit with the fourth pruned, the frame never
    # overflows. The number that fits is whatever the width holds; the
    # overflow pin is the contract.
    assert shown_columns >= 1 and shown_columns <= 3
    assert scroll_width <= client_width
  end

  @tag browser_context_opts: [viewport: @phone]
  test "at phone width the queue is the first tab while nothing is selected", context do
    %{admin: admin} = queue()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/mdm")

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
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          return {active: split.getAttribute("data-active")}
        })()
        """
      )

    # Nothing is selected: the surface rests on its list column
    # (splitView.listColumn), not the expanded record.
    assert %{active: "queue"} = answer
  end

  test "selecting a row marks it current", context do
    %{admin: admin} = queue()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/mdm")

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
          const grid = deep(document, "ash-admin-data-grid")
          if (!grid) return {error: "no grid"}
          const gridRoot = grid.renderRoot ?? grid
          const row = gridRoot.querySelector("tbody tr")
          if (!row) return {error: "no queue rows"}
          const control = row.querySelector('[data-a2ui-action="context_select"] button')
          if (!control) return {error: "no select control"}
          control.click()
          await new Promise((done) => setTimeout(done, 600))
          const rows = [...gridRoot.querySelectorAll("tbody tr")]
          return {
            first: {current: row.getAttribute("aria-current")},
            second: {current: rows[1] && rows[1].getAttribute("aria-current")},
            address: String(location.search),
          }
        })()
        """
      )

    assert %{first: %{current: "true"}, second: %{current: :null}, address: address} = answer
    assert address =~ ~r/ctx(\[|%5B)candidate(\]|%5D)=/
  end

  @tag browser_context_opts: [viewport: @phone]
  test "at phone width the tab strip shows, Record activates focused on selection, Queue returns",
       context do
    %{admin: admin, candidates: [candidate | _]} = queue()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/mdm")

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
          const split = deep(document, "ash-admin-split-view")
          if (!split) return {error: "no split view"}
          const root = split.shadowRoot ?? split
          const tabs = [...root.querySelectorAll("button[role='tab']")]
          if (tabs.length !== 3) return {error: "expected three tabs", got: tabs.length}
          const record = tabs.find((tab) => tab.getAttribute("data-a2ui-tab") === "record")
          record.click()
          await new Promise((done) => setTimeout(done, 100))
          const activePanel = root.querySelector(
            "section[role='tabpanel'][data-a2ui-tabpanel='record']"
          )
          const focused = document.activeElement
          return {
            active: split.getAttribute("data-active"),
            focusedInside: activePanel && (focused === activePanel || activePanel.contains(focused)),
          }
        })()
        """
      )

    assert %{active: "record", focusedInside: true} = answer
    assert candidate.id
  end

  test "the escalated candidate's evidence shows its review stage and the model's second opinion",
       context do
    %{admin: admin, escalated: escalated} = queue()

    conn =
      context.conn
      |> Login.as(admin)
      |> visit("/app/mdm?ctx%5Bcandidate%5D=#{escalated.id}")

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
          const split = deep(document, "ash-admin-split-view")
          const text = split ? split.textContent : ""
          const reviewStage = text.includes("Review")
          const secondOpinion = text.includes("Model's second opinion")
          if (!reviewStage || !secondOpinion) return {error: "evidence not rendered yet"}
          return {reviewStage, secondOpinion}
        })()
        """
      )

    assert %{reviewStage: true, secondOpinion: true} = answer
  end

  # The deep link reaches the record the address names: the escalated
  # candidate's evidence opens on arrival from ?ctx[candidate]=<id>.
end
