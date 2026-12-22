if Code.ensure_loaded?(AshJourneys.Manifest.Measurement) do
  defmodule AshBrowserTests.Journeys.EvidenceCurrentTest do
    use ExUnit.Case, async: true

    alias AshBrowserTests.Journeys.Evidence

    test "a current line takes its state before its children's colon, in the snapshot's syntax" do
      assert Evidence.current_line(~s(  - link "4 Not reviewed":), "true") ==
               ~s(  - link "4 Not reviewed" [current]:)

      assert Evidence.current_line(~s(- link "Contracts"), "page") ==
               ~s(- link "Contracts" [current=page])
    end
  end
end
