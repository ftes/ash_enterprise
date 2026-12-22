defmodule AshEnterpriseWeb.E2E.JourneyBrokenAnchorTest do
  @moduledoc """
  The Journeys job's tour check (`tours: :all`, `test/e2e/journeys/journeys_test.exs`)
  on this application's own pages and tour player, with a broken anchor: the teams
  table is not on the page the journey opens for it (`AshEnterpriseWeb.E2E.MovedTableHost`),
  so the tour step of the step that searches it points at nothing. The step fails
  with the tour's named reason, before it acts, and records that its tour was not
  checked, so the run is neither passed nor approvable.

  It runs with the browser tier's own tests, not in `test/e2e/journeys/`: the
  Journeys job's run is the one `mix ash_journeys.approve` takes whole, and a run
  holding a journey no configured module declares, or a failed one, is refused whole.
  """

  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Journeys
  alias AshEnterpriseWeb.E2E.MovedTableHost
  alias AshEnterpriseWeb.E2E.SearchJourney
  alias AshJourneys.Manifest

  # A journey's figures are its own; the driver's end-of-test screenshot would add one.
  @moduletag screenshot: false
  @moduletag timeout: 180_000

  @tag tours: :all
  @tag browser_context_opts: Journeys.framing("en")
  test "a tour step whose anchor names nothing on the page fails its step, with the reason",
       context do
    error =
      assert_raise ExUnit.AssertionError, fn ->
        Journeys.run!(MovedTableHost, {SearchJourney, :search_the_teams, "en"}, context)
      end

    assert error.message =~
             ~r/tour of surface teams, at its step search: the tour stopped .* names nothing on the page/

    [_, dir] = Regex.run(~r/\(run manifest and figures in (.+)\)$/, error.message)
    {:ok, manifest} = Manifest.read(Path.join(dir, Manifest.file_name()))

    assert manifest.status == :failed
    assert [%{name: "search", status: :failed, tour_checked: false}] = manifest.steps
  end
end
