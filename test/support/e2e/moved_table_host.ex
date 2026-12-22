defmodule AshEnterpriseWeb.E2E.MovedTableHost do
  @moduledoc """
  `AshEnterpriseWeb.E2E.JourneyHost` with the teams table moved off the page a journey
  opens for it: `open(:teams)` lands on the launcher (`/app`), which renders no table.
  The journey's tour still anchors its steps on the teams surface's A2UI manifest, as
  a reader's "Show me" would, so a step on the table has a tour step that points at
  nothing on the page: a broken anchor, as when a control moves or is renamed.

  The browser tier runs `AshEnterpriseWeb.E2E.SearchJourney` over it with the
  Journeys job's tour check (`tours: :all`) in
  `test/e2e/journey_broken_anchor_test.exs`.
  """

  @behaviour AshBrowserTests.Journeys.Host

  alias AshEnterpriseWeb.E2E.JourneyHost

  @impl true
  def path(:teams, _bindings), do: "/app"
  def path(surface, bindings), do: JourneyHost.path(surface, bindings)

  @impl true
  defdelegate sign_in(conn, user, context), to: JourneyHost
  @impl true
  defdelegate manifest_opts(locale), to: JourneyHost
  @impl true
  defdelegate mask(region), to: JourneyHost
  @impl true
  defdelegate visible_data(bindings), to: JourneyHost
  @impl true
  defdelegate assert_audit(correlation_id, acted, context), to: JourneyHost
  @impl true
  defdelegate created(acted, context), to: JourneyHost
  @impl true
  defdelegate task(task, context), to: JourneyHost
  @impl true
  defdelegate run_scheduled(context), to: JourneyHost
  @impl true
  defdelegate operated_begin(begun, credentials, context), to: JourneyHost
  @impl true
  defdelegate operated_sign_in(conn, persona, credentials, context), to: JourneyHost
  @impl true
  defdelegate operated_finish(token, manifest, credentials, context), to: JourneyHost
end
