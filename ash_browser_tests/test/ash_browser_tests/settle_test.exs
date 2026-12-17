defmodule AshBrowserTests.SettleTest do
  @moduledoc false
  # The settle wait reads the page's LiveView: a join still under way does not
  # spend the time a page has to settle, and a join that never comes has its own.
  use AshBrowserTests.Case, async: true

  import ExUnit.CaptureLog

  alias AshBrowserTests.Settle

  test "a page whose LiveView joins late still settles within a short budget", %{conn: conn} do
    conn = PhoenixTest.visit(conn, "/join?ms=1500")
    started = System.monotonic_time(:millisecond)

    {_conn, state} = Settle.wait!(conn, timeout: 500)

    assert state["settled"] == true
    assert state["unconnected"] == 0
    # The join took longer than the budget the wait was given.
    assert System.monotonic_time(:millisecond) - started >= 1_000
  end

  test "a page that does not settle once joined fails on the budget", %{conn: conn} do
    conn = PhoenixTest.visit(conn, "/busy")

    error = assert_raise ExUnit.AssertionError, fn -> Settle.wait!(conn, timeout: 500) end

    assert error.message =~ "did not settle within 500ms of joining"
    assert error.message =~ ~s("busy" => 1)
    assert error.message =~ ~s("unconnected" => 0)
  end

  test "a page whose LiveView never joins fails on the join timeout, naming phx-error",
       %{conn: conn} do
    capture_log(fn ->
      conn = PhoenixTest.visit(conn, "/join?crash=1")

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Settle.wait!(conn, timeout: 500, join_timeout: 3_000)
        end

      assert error.message =~ "did not join within 3000ms (it shows phx-error"
      assert error.message =~ ~s("errored" => 1)
    end)
  end
end
