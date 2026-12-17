defmodule AshBrowserTests.RowActionsMenuTest do
  @moduledoc """
  Contract row 3 (ADR 0095) at the helper level: a row's third action sits
  behind its "More actions" reveal — genuinely hidden until the reveal is
  activated — and `RowActions.perform/4` opens the reveal itself when the
  named control is not visible, then drives the action. The first action
  still runs from the row directly.
  """

  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Browser
  alias AshBrowserTests.RowActions
  alias AshBrowserTests.Fixture.Endpoint

  defp action(id, label),
    do: %{
      id: id,
      label: label,
      ash_action: :archive,
      attributes: %{row_id: "data-a2ui-row-id", action: "data-a2ui-action"}
    }

  defp sign_in_and_create_a_widget(conn) do
    conn
    |> Browser.sign_in(%{"user" => "alice"}, Endpoint.session_options())
    |> visit("/widgets")
    |> assert_connected()
    |> Fluffy.click(Fluffy.Locator.by_css("#create-widget"))
    |> assert_deep("[data-a2ui-row-id]", text: "Widget")
  end

  defp row_id(conn) do
    Fluffy.Playwright.evaluate(
      conn,
      "document.querySelector('[data-a2ui-row-id]').getAttribute('data-a2ui-row-id')"
    )
  end

  test "the first action runs from the row directly", %{conn: conn} do
    conn = sign_in_and_create_a_widget(conn)
    id = row_id(conn)

    row = %{id: id, text: "Widget", inputs: %{}}

    conn = RowActions.perform(conn, row, action("activate", "Activate"))

    assert Browser.assert_deep(conn, ~s([data-a2ui-row-id="#{id}"]))
  end

  test "a hidden third action runs through the row's More actions reveal", %{conn: conn} do
    conn = sign_in_and_create_a_widget(conn)
    id = row_id(conn)

    # The archive control is genuinely hidden until the reveal opens: two
    # visible actions precede it, and the span starts hidden.

    hidden =
      Fluffy.Playwright.evaluate(
        conn,
        "document.querySelector('[data-a2ui-more-actions]').hidden"
      )

    assert hidden == true, "the archive control starts visible"

    row = %{id: id, text: "Widget", inputs: %{}}

    conn = RowActions.perform(conn, row, action("archive", "Archive"))

    # The reveal opened through the page (the server holds open_menu), not a
    # programmatic click on a still-hidden control.

    expanded =
      Fluffy.Playwright.evaluate(
        conn,
        ~s{document.querySelector('[data-a2ui-reveal="actions"]').getAttribute('aria-expanded')}
      )

    assert expanded == "true", "the reveal never opened"

    assert Browser.assert_deep(
             conn,
             ~s([data-a2ui-row-id="#{id}"]),
             text: "(archived)",
             timeout: 15_000
           )
  end
end
