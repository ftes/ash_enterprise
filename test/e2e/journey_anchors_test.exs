defmodule AshEnterpriseWeb.E2E.AnchorsTest do
  @moduledoc """
  A journey's anchored steps on the users table the application renders, in English and
  French: a sort and a page turn through the table's manifest anchors, each
  proved by the query state it changed, and a `back` in the browser's history
  proved by the address and query state it restores.

  It runs with the browser tier's own tests, not in `test/e2e/journeys/`, for
  the reason `AshEnterpriseWeb.E2E.SearchTest` gives.
  """

  use AshBrowserTests.Journeys,
    host: AshEnterpriseWeb.E2E.JourneyHost,
    journeys: [AshEnterpriseWeb.E2E.AnchorsJourney],
    evidence: true,
    async: true
end
