defmodule AshBrowserTests.A2uiManifestTest do
  use ExUnit.Case, async: true

  alias AshBrowserTests.A2uiManifest

  @v3 %{version: 3, surface_id: "orders", row_actions: []}

  test "a version 3 manifest, and no manifest, pass" do
    assert A2uiManifest.check!(@v3) == @v3
    assert A2uiManifest.check!(nil) == nil
  end

  test "a version 2 manifest raises, naming the surface and both versions" do
    assert_raise ArgumentError, ~r/takes A2UI manifest version 3.*"orders".*version 2/s, fn ->
      A2uiManifest.check!(%{@v3 | version: 2})
    end
  end

  test "a manifest with no version raises" do
    assert_raise ArgumentError, ~r/has version nil/, fn ->
      A2uiManifest.check!(Map.delete(@v3, :version))
    end
  end
end
