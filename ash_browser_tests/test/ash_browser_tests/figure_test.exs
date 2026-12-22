defmodule AshBrowserTests.FigureTest do
  @moduledoc false
  # A figure's masks in a real browser: a host stylesheet cannot hide them, they
  # reach into open shadow roots, and a mask that matches nothing fails the capture.
  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Figure
  alias AshJourneys.Raster

  # Playwright's default mask colour.
  @magenta <<255, 0, 255, 255>>

  defp page(conn, html, script \\ "null") do
    conn =
      conn
      |> Fluffy.visit("/plain")
      |> assert_connected()

    expression = """
    (() => {
      document.body.insertAdjacentHTML("beforeend", #{Jason.encode!(html)})
      #{script}
      return true
    })()
    """

    true = Fluffy.Playwright.evaluate(conn, expression)
    conn
  end

  defp path, do: Path.join(["tmp", "figure", "#{System.unique_integer([:positive])}.png"])

  defp painted(png) do
    {:ok, raster} = Raster.decode(png)
    for <<pixel::binary-size(4) <- raster.rgba>>, pixel == @magenta, reduce: 0, do: (n -> n + 1)
  end

  @probe ~s(<div id="probe" style="padding: 8px; background: white; color: black">) <>
           ~s(Created <span id="probe-date">Monday 30 November</span></div>)

  test "a mask paints over its region, and nothing else is magenta", %{conn: conn} do
    conn = page(conn, @probe)
    {_conn, unmasked} = Figure.capture(conn, path(), selector: "#probe")
    {_conn, masked} = Figure.capture(conn, path(), selector: "#probe", mask: ["#probe-date"])

    assert painted(unmasked.png) == 0
    assert painted(masked.png) > 0
  end

  for rule <- [
        ":not(:defined) { visibility: hidden }",
        ":not(:defined) { visibility: hidden !important }"
      ] do
    test "a host's #{rule} does not hide the mask", %{conn: conn} do
      conn = page(conn, "<style>#{unquote(rule)}</style>" <> @probe)
      {_conn, figure} = Figure.capture(conn, path(), selector: "#probe", mask: ["#probe-date"])

      assert painted(figure.png) > 0
    end
  end

  test "a mask reaches an element inside an open shadow root", %{conn: conn} do
    conn =
      page(
        conn,
        ~s(<div id="probe" style="padding: 8px; background: white"></div>),
        "document.getElementById('probe').attachShadow({mode: 'open'}).innerHTML = " <>
          ~s('<span id="shadow-date">Monday 30 November</span>')
      )

    {_conn, figure} = Figure.capture(conn, path(), selector: "#probe", mask: ["#shadow-date"])
    assert painted(figure.png) > 0
  end

  test "a mask that matches no element fails the capture, and writes nothing", %{conn: conn} do
    conn = page(conn, @probe)
    path = path()

    error =
      assert_raise ExUnit.AssertionError, fn ->
        Figure.capture(conn, path,
          selector: "#probe",
          mask: ["#probe-date", {"#no-such-date", "6rem"}],
          timeout: 1_000
        )
      end

    assert error.message =~ ~s(figure #{path}: mask "#no-such-date" matches no element)
    refute File.exists?(path)
  end
end
