defmodule AshEnterpriseWeb.PhoneWidthSpecTest do
  @moduledoc """
  `test/playwright/phone_width_test.exs` measures every page on a phone. It reads the surfaces from
  /app, so a page that is no surface has to be named there, and so does every page that takes
  an id. This fails for one that is not.
  """
  use ExUnit.Case, async: true

  alias AshEnterprise.Surfaces

  @spec_file "test/playwright/phone_width_test.exs"

  # They draw nothing: each sends the reader on to /app.
  @redirects ["/app/demo", "/app/hub"]

  test "a page of /app is a surface, or the phone spec names it" do
    surfaces = MapSet.new(Surfaces.all(), & &1.path)
    spec = File.read!(@spec_file)

    unmeasured =
      for %{verb: :get, path: "/app" <> _ = path} <-
            Phoenix.Router.routes(AshEnterpriseWeb.Router),
          not String.contains?(path, [":", "*"]),
          path not in surfaces and path not in @redirects,
          not String.contains?(spec, inspect(path)),
          uniq: true,
          do: path

    assert unmeasured == []
  end

  test "a page of /app that takes an id is named in the phone spec" do
    spec = File.read!(@spec_file)

    with_ids =
      for %{verb: :get, path: "/app" <> _ = path, plug: Phoenix.LiveView.Plug} <-
            Phoenix.Router.routes(AshEnterpriseWeb.Router),
          String.contains?(path, ":"),
          uniq: true,
          do: path

    assert "/app/artifacts/:type/:id" in with_ids
    assert Enum.reject(with_ids, &String.contains?(spec, inspect(&1))) == []
  end
end
