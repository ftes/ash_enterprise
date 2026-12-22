defmodule AshEnterprise.BrandTest do
  # Async: each test overrides :product_name for its own process tree (ScopedEnv.Test).
  use ExUnit.Case, async: true

  alias AshEnterprise.Brand
  alias ScopedEnv.Test, as: Env

  test "unconfigured, the product is the template's own name" do
    Env.delete_env(:ash_enterprise, :product_name)
    assert Brand.product_name() == "Ash Enterprise"

    Env.put_env(:ash_enterprise, :product_name, "")
    assert Brand.product_name() == "Ash Enterprise"
  end

  test "a deployment renames itself by configuration" do
    Env.put_env(:ash_enterprise, :product_name, "Dogfood")
    assert Brand.product_name() == "Dogfood"
  end

  test "the ACP agent introduces itself by the product name" do
    Env.put_env(:ash_enterprise, :product_name, "Dogfood Ops")

    assert %{name: "dogfood-ops", title: "Dogfood Ops", version: version} =
             Brand.acp_agent_info()

    assert version == to_string(Application.spec(:ash_enterprise, :vsn))
  end
end
