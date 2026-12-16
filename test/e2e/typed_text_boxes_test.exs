defmodule AshEnterpriseWeb.E2E.TypedTextBoxesTest do
  @moduledoc """
  What a person has typed into a page's own text box survives the page being drawn again
  while they write. Recovery's reason boxes are drawn again when the request moves (a
  colleague approves it) and when the person simulates a rerun; the assistant's ask box is
  drawn again each second while an answer runs, and when the answer arrives.

  The person has moved on from the box each time (to read the page, or to press a button),
  because a box that has the focus is kept by the page anyway.
  """

  use AshBrowserTests.Case, async: false

  alias AshBrowserTests.Browser
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution
  alias AshEnterprise.Test.AssistantFixtures
  alias AshEnterprise.Test.AssistantFixtures.ScriptedModel
  alias AshEnterprise.Test.Execution.{NoteTaker, Runs}
  alias AshEnterpriseWeb.E2E.Login
  alias PhoenixTest.Playwright

  test "a reason being written for Recovery survives the request moving, and a simulation",
       %{conn: conn} do
    clinic = Runs.clinic!()
    admin = clinic.admin

    draft =
      Execution.register_agent_from_code!(NoteTaker, actor: admin.actor, tenant: admin.tenant)

    %{"invocation_id" => id} =
      Execution.request_agent_publish!(draft.id, %{}, actor: admin.actor, tenant: admin.tenant)

    conn =
      conn
      |> Login.as(admin)
      |> visit("/app/recovery/#{id}")
      |> Browser.assert_connected()
      |> assert_has("#cancel-reason")
      |> Playwright.type("#cancel-reason", "Asked twice by mistake")
      |> Playwright.click("#status")
      |> moved("#status", "text")

    # A colleague approves the request while the reason is being written.
    row = Execution.get_invocation!(id, authorize?: false, tenant: admin.tenant)
    task = Ash.load!(row, :approval_task, authorize?: false).approval_task

    HumanTask
    |> Ash.ActionInput.for_action(:approve, %{record_id: task.id},
      actor: clinic.approver.actor,
      tenant: admin.tenant
    )
    |> Ash.run_action!()

    Execution.apply_invocation_decision!(row, Runs.oban(admin.tenant))

    assert_moved(conn)
    assert value(conn, "#cancel-reason") == "Asked twice by mistake"

    # Cancelled with that reason; the rerun's own reason survives Simulate.
    conn
    |> Playwright.click("#cancel")
    |> assert_has("#rerun-reason", timeout: 10_000)
    |> Playwright.type("#rerun-reason", "The registry is back")
    |> Playwright.click("#simulate")
    |> assert_has("#simulation", timeout: 10_000)

    assert value(conn, "#rerun-reason") == "The registry is back"
  end

  test "the next question being written survives the answer running and arriving",
       %{conn: conn} do
    AssistantFixtures.in_zone!()
    ctx = AssistantFixtures.tenant!()
    AssistantFixtures.published!(ctx)
    ScriptedModel.script!([{:text, "SYNTHETIC: three tasks are due today."}])

    conn =
      conn
      |> Login.as(ctx)
      |> visit("/app/agent")
      |> Browser.assert_connected()
      |> assert_has("#ask-question")
      |> Playwright.type("#ask-question", "SYNTHETIC: what is due today?")
      |> Playwright.click("#ask-send")
      |> assert_has("#live-turn", timeout: 10_000)
      |> Playwright.type("#ask-question", "SYNTHETIC: and tomorrow?")
      |> Playwright.click("#live-turn")
      |> moved("#live-turn", "text")

    # A second of the answer running draws the page again.
    assert_moved(conn)
    assert value(conn, "#ask-question") == "SYNTHETIC: and tomorrow?"

    # The answer arrives.
    for run <- Execution.list_agent_runs!(authorize?: false, tenant: ctx.tenant),
        do: AssistantFixtures.run_out!(run)

    conn
    |> refute_has("#live-turn", timeout: 15_000)
    |> assert_has("#turns article", text: "three tasks are due today", timeout: 10_000)

    assert value(conn, "#ask-question") == "SYNTHETIC: and tomorrow?"
  end

  # A promise kept in the page that settles once `selector`'s `what` (an attribute, or its
  # text) has changed: the page has been drawn again with something new.
  defp moved(conn, selector, what) do
    read =
      if what == "text",
        do: "(el) => el && el.textContent",
        else: "(el) => el && el.getAttribute('#{what}')"

    Playwright.evaluate(conn, """
    (() => {
      const read = #{read}
      const before = read(document.querySelector('#{selector}'))
      window.__moved = new Promise((done) => {
        const check = () => {
          if (read(document.querySelector('#{selector}')) !== before) {
            observer.disconnect()
            requestAnimationFrame(() => requestAnimationFrame(() => done(true)))
          }
        }
        const observer = new MutationObserver(check)
        observer.observe(document.body, {subtree: true, childList: true, attributes: true, characterData: true})
        setTimeout(() => { observer.disconnect(); done(false) }, 15000)
      })
    })()
    """)

    conn
  end

  defp assert_moved(conn), do: assert(answer(conn, "window.__moved") == true)

  defp value(conn, selector),
    do: answer(conn, "document.querySelector('#{selector}').value")

  defp answer(conn, expression) do
    parent = self()
    ref = make_ref()
    Playwright.evaluate(conn, expression, &send(parent, {ref, &1}))
    assert_receive {^ref, answer}, 20_000
    answer
  end
end
