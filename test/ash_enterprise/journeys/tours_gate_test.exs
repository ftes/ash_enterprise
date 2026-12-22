defmodule AshEnterprise.Journeys.ToursGateTest do
  @moduledoc """
  The Journeys job checks every tour: each journey this application declares is run
  by `AshEnterpriseWeb.E2E.JourneysTest` (`test/e2e/journeys/journeys_test.exs`) with `tours: :all`, so a step whose tour
  does not point at the element the step acts on fails the run, and the run is then
  not approvable (`AshBrowserTests.Journeys`, "Tours").

  That a broken anchor fails such a run is the runner's own test
  (`ash_browser_tests/test/ash_browser_tests/journey_tours_test.exs`: an anchor
  removed from the page, matching two elements, an overlay that never starts, a
  highlight on another element). What this test holds is the wiring: the job's
  module does not quietly run with tours off, which would pass every moved button, and
  approval does not take a run that did not check them.
  """

  use ExUnit.Case, async: true

  # The browser tier's files are not loaded by a plain `mix test`, so the module's
  # `use` is read from its source.
  @journeys_job "test/e2e/journeys/journeys_test.exs"

  test "the Journeys job's module uses the runner with tours on" do
    {_ast, uses} =
      @journeys_job
      |> File.read!()
      |> Code.string_to_quoted!()
      |> Macro.prewalk([], fn
        {:use, _meta, [{:__aliases__, _, [:AshBrowserTests, :Journeys]}, opts]} = node, acc ->
          {node, [opts | acc]}

        node, acc ->
          {node, acc}
      end)

    assert [opts] = uses
    # `:all`: a journey not yet proven is checked too, so the run that approves it has.
    assert Keyword.get(opts, :tours) == :all
  end

  test "approval requires that the run checked the tours" do
    assert Application.get_env(:ash_journeys, :tours) == true
  end

  test "the Journeys job runs that module" do
    ci = File.read!(Path.join(File.cwd!(), ".github/workflows/ci.yml"))
    assert ci =~ ~r/Journeys\n\s+run: mix test\.browser test\/e2e\/journeys\n/
  end
end
