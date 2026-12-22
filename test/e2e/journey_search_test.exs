defmodule AshEnterpriseWeb.E2E.SearchTest do
  @moduledoc """
  A journey's `search` on a table the application renders: the runner types into
  the box and clicks the control the catalog marks as applying the query, and the
  step fails unless the table read again for it.

  It runs with the browser tier's own tests, not in `test/e2e/journeys/`: the
  Journeys job's run is the one `mix ash_journeys.approve` takes whole, and a run
  holding a journey no configured module declares is refused whole.
  """

  use AshBrowserTests.Journeys,
    host: AshEnterpriseWeb.E2E.JourneyHost,
    journeys: [AshEnterpriseWeb.E2E.SearchJourney],
    async: true
end
