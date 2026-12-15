defmodule AshEnterpriseWeb.E2E.TypedWhileRefreshingTest do
  @moduledoc """
  What a person has typed into a live page survives its refresh. A task added while they
  type makes Action items read its rows again; the form they have open stays open, with
  their words in it. Explore's form to save a set is asked the same, and so is the Helper,
  whose surface refreshes through the page's own transport (`AshEnterpriseWeb.A2ui.Host`).
  Submitting the form still closes it.

  A write in another organization does not refresh the page at all
  (`AshEnterpriseWeb.OrganizationRefreshTest`); it is asked here too, because the form must
  not close for it either.
  """

  use AshBrowserTests.Case, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshBrowserTests.Browser
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Flags
  alias AshEnterprise.Ledger.UserAnnouncer
  alias AshEnterprise.Platform.Seeder
  alias AshEnterpriseWeb.E2E.Login
  alias PhoenixTest.Playwright

  @typed "Send Dana the Q3 deck"
  @create ~s([data-a2ui-action="start_create"])
  @title ~s([data-a2ui-field="/form/title"])

  for writer <- [:the_same_person, :a_colleague] do
    test "Action items keeps a typed title when #{writer} adds a task", %{conn: conn} do
      ctx = tenant!()
      writer = writer(unquote(writer), ctx)
      conn = conn |> Login.as(ctx) |> visit("/app/action-items") |> typed()

      Task.capture!("From the phone", %{}, actor: writer.actor, tenant: writer.tenant)
      assert_refreshed(conn)

      assert title(conn) == @typed
    end
  end

  test "Action items keeps a typed title when another organization adds a task", %{conn: conn} do
    ctx = tenant!()
    other = tenant!()
    conn = conn |> Login.as(ctx) |> visit("/app/action-items") |> typed()

    Task.capture!("Not for this page", %{}, actor: other.actor, tenant: other.tenant)
    # Their write is not heard: a task of this organization, added after it, is the
    # refresh that has to come, and the title is asked after both.
    Task.capture!("From the phone", %{}, actor: ctx.actor, tenant: ctx.tenant)
    assert_refreshed(conn)

    assert title(conn) == @typed
    conn |> refute_deep("*", text: "Not for this page")
  end

  test "submitting the form still closes it, and lists the new task", %{conn: conn} do
    ctx = tenant!()

    conn
    |> Login.as(ctx)
    |> visit("/app/action-items")
    |> typed()
    |> Playwright.click(~s([data-a2ui-action="submit_form"] button >> nth=0))
    |> assert_deep("*", text: @typed, timeout: 15_000)
    |> assert_closed()

    assert [%{title: @typed}] = Ash.read!(Task, actor: ctx.actor, tenant: ctx.tenant)
  end

  test "Explore keeps a typed name for a set when a task is added", %{conn: conn} do
    ctx = tenant!()
    Flags.set_flag!("ont_explore", %{state: :on}, actor: ctx.actor, tenant: ctx.tenant)

    conn =
      conn
      |> Login.as(ctx)
      |> visit("/app/explore?type=#{inspect(Task)}")
      |> typed()

    Task.capture!("From the phone", %{}, actor: ctx.actor, tenant: ctx.tenant)
    assert_refreshed(conn)

    assert title(conn) == @typed
  end

  test "the Helper keeps a typed request and a typed search when the rows change", %{conn: conn} do
    search = ~s([data-a2ui-field="/query/search"])
    request = "Show me who joined this week"

    conn =
      conn
      |> Login.as(Seeder.seed_legacy_estate())
      |> visit("/agent")
      |> assert_connected()
      |> Playwright.click("#open-legacy_users")
      |> assert_deep(search, timeout: 15_000)
      |> Playwright.type("#agent-request input", request)
      |> Playwright.type(search <> " input", "whit")
      |> listen()

    %{rows: [[id]]} =
      AshEnterprise.Repo.query!(
        "SELECT id FROM legacy.users WHERE deleted_at IS NULL ORDER BY id LIMIT 1"
      )

    UserAnnouncer.announce([%{id: 1, operation: "update", primary_key: %{"id" => id}}])
    assert_refreshed(conn)

    assert field(conn, search) == "whit"
    assert answer(conn, ~s|document.querySelector("#agent-request input").value|) == request
  end

  defp writer(:the_same_person, ctx), do: ctx
  defp writer(:a_colleague, ctx), do: member!(ctx, "Colleague", [{Task, :read, :basic}])

  # The page with its form open and @typed in its first field, waiting for a refresh.
  defp typed(conn) do
    conn =
      conn
      |> assert_connected()
      |> assert_deep(@create, timeout: 15_000)
      |> Playwright.click(@create <> " button >> nth=0")
      |> assert_deep(@title, timeout: 10_000)
      |> Playwright.type(@title <> " input", @typed)

    assert title(conn) == @typed
    listen(conn)
  end

  # The next refresh, once the page has drawn it.
  defp listen(conn) do
    Playwright.evaluate(conn, """
    (() => {
      window.__refreshed = new Promise((done) =>
        window.addEventListener("phx:a2ui:messages", () =>
          requestAnimationFrame(() => requestAnimationFrame(() => done(true))), {once: true}))
    })()
    """)

    conn
  end

  defp assert_refreshed(conn), do: assert(answer(conn, "window.__refreshed") == true)

  defp assert_closed(conn) do
    assert answer(conn, """
           new Promise((done) => {
             #{Browser.walker()}
             const started = Date.now()
             const look = () => {
               if (!deep(document, '#{@title}').some((el) => el.checkVisibility())) done(true)
               else if (Date.now() - started > 10000) done(false)
               else setTimeout(look, 100)
             }
             look()
           })
           """),
           "the form is still open after it was submitted"

    conn
  end

  # What the open form's title field holds. A field the page has hidden is a closed form.
  defp title(conn), do: field(conn, @title)

  defp field(conn, selector) do
    answer(conn, """
    (() => {
      #{Browser.walker()}
      const host = deep(document, '#{selector}').find((el) => el.checkVisibility())
      const input = host && deep(host.shadowRoot || host, "input")[0]
      return input ? input.value : "the form is closed"
    })()
    """)
  end

  defp answer(conn, expression) do
    parent = self()
    ref = make_ref()
    Playwright.evaluate(conn, expression, &send(parent, {ref, &1}))
    assert_receive {^ref, answer}, 15_000
    answer
  end
end
