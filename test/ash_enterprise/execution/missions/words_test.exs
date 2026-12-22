defmodule AshEnterprise.Execution.Missions.WordsTest do
  @moduledoc """
  What a check found and what a run did, in words: never the rule's own text, an id or a code.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Execution.Missions.Words

  defp row(state, observe, more \\ %{}),
    do: Map.merge(%{state: state, check: :observed, why: nil, observe: observe}, more)

  defp call("licence_document_record_finding"), do: "Proposal: Licence document"
  defp call(_unknown), do: nil

  @record [%{"type" => "tool_called", "target" => "licence_document_record_finding"}]

  test "what the check found, met or not" do
    assert Words.found(row(:met, @record), &call/1) ==
             "It asked for “Proposal: Licence document”."

    assert Words.found(row(:not_met, @record), &call/1) ==
             "It never asked for “Proposal: Licence document”."

    assert Words.found(row(:not_met, [%{"type" => "tool_called", "target" => "gone"}]), &call/1) ==
             "It never asked for a call this application does not know."
  end

  test "of several observations, one that does not hold is not named as the one" do
    two = @record ++ [%{"type" => "max_steps", "limit" => 4}]

    assert Words.found(row(:not_met, two), &call/1) ==
             "Not all of these held: It asked for “Proposal: Licence document”. It took at most 4 steps."
  end

  test "where it is not known, why" do
    assert Words.found(row(:unknown, @record, %{why: :no_run}), &call/1) ==
             "No run has been started."
  end

  test "why a run ended, never its code" do
    assert Words.ended("criteria_not_met") == "a criterion was not met"
    assert Words.ended("something_new") == "for a reason this page cannot name"
  end

  test "a turn names the calls it asked for, once each" do
    assert Words.turn([]) == "The model answered."

    assert Words.turn(["Reading: Licence document", "Reading: Licence document"]) ==
             "The model asked for 2 calls: “Reading: Licence document” (2 times)"
  end
end
