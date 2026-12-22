defmodule AshEnterprise.DataCaseSandboxTest do
  @moduledoc """
  A test's sandbox owner holds its connection for as long as the test may run. The sandbox
  disconnects an owner after two minutes unless told otherwise, so a test tagged with a
  longer timeout used to lose its connection part way through, and the next query, its own
  or a drained job's, failed with `DBConnection.OwnershipError`.
  """
  use ExUnit.Case, async: true

  alias AshEnterprise.DataCase

  test "a test given longer than two minutes owns its connection that long" do
    assert DataCase.sandbox_options(%{async: false, timeout: 180_000}) ==
             [shared: true, ownership_timeout: 180_000]

    assert DataCase.sandbox_options(%{async: true, timeout: :infinity}) ==
             [shared: false, ownership_timeout: :infinity]
  end

  test "a test within two minutes keeps the sandbox's own timeout" do
    assert DataCase.sandbox_options(%{async: true}) == [shared: false]
    assert DataCase.sandbox_options(%{async: false, timeout: 60_000}) == [shared: true]
    assert DataCase.sandbox_options(%{async: false, timeout: 120_000}) == [shared: true]
  end
end
