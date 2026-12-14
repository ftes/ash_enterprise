defmodule AshEnterpriseWeb.PhoneWidthSpecTest do
  @moduledoc """
  `assets/e2e/phone_width.spec.ts` measures every page on a phone. It reads the surfaces from
  /app, so a page that is no surface has to be named there. This fails for one that is not.
  """
  use ExUnit.Case, async: true

  alias AshEnterprise.Surfaces

  @spec_file "assets/e2e/phone_width.spec.ts"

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
end
