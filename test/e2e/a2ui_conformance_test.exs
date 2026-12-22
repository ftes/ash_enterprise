defmodule AshEnterpriseWeb.E2E.A2uiConformanceTest do
  @moduledoc """
  The host conformance assertions (ADR 0070's rollout gate) on the one
  always-live surface here, `/app/legacy-users`:

  - the surface hydrates: no skeleton left stuck, the surface's own
    element is in the DOM, and the browser reports no console error,
    page error or 5xx.

  The metrics ring (`_ashA2uiMetrics`) and the scoped-pending timing are
  JS-side structures the AshBrowserTests DOM API cannot read; those
  assertions live in ash_a2ui's own browser suite
  (`scripts/live-tests.sh test/live/responsiveness_test.exs`), which
  runs against the same hook and catalogs this pin ships.
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Test.AssistantFixtures
  alias AshEnterpriseWeb.E2E.Login

  test "the legacy users surface hydrates clean", %{conn: conn} do
    ctx = AssistantFixtures.tenant!()

    conn
    |> Login.as(ctx)
    |> visit("/app/legacy-users")
    |> assert_connected()
    # Hydrated: the skeleton the surface paints while it connects is gone,
    # and what replaced it is the surface's own element.
    |> refute_deep("[data-ash-a2ui-skeleton]")
    |> assert_deep("#ash-a2ui-surface")
    |> assert_no_browser_failures()
  end
end
