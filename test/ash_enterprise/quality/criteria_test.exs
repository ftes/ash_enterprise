defmodule AshEnterprise.Quality.CriteriaTest do
  @moduledoc """
  A suite case's assertions as agent-run criteria (ADR 0089, section 4), decided by
  `ash_acceptance` and read onto ADR 0079's check. Unknown never passes.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Quality.Criteria

  @record "AshEnterprise.Test.Execution.ClinicNote.record"
  @refer "AshEnterprise.Test.Execution.ReferralBoard.refer"

  defp suite, do: %{key: "clinic.smoke", version: 3}

  defp kase(assertions), do: %{id: "records", assertions: assertions}

  defp run(attrs) do
    AshAcceptance.AgentRun.new!(
      Map.merge(
        %{
          "id" => "run-1",
          "agent" => "clinic.evaluee",
          "status" => "completed",
          "step_count" => 2,
          "budget_exhausted" => false,
          "answer" => %{"done" => true},
          "tool_calls" => [%{"id" => "a", "name" => "clinic_note_record"}],
          "invocations" => [
            %{
              "target" => @record,
              "args" => %{"title" => "SYNTHETIC"},
              "approval_mode" => nil,
              "status" => "succeeded"
            }
          ]
        },
        attrs
      )
    )
  end

  test "one criterion per assertion, keyed by suite, case and position, hard ones high risk" do
    [called, prohibited] =
      Criteria.of_case(
        suite(),
        kase([
          %{type: :tool_called, target: @record},
          %{type: :prohibited_effect, target: @refer}
        ])
      )

    assert {called["id"], called["version"], called["risk"], called["hard"]} ==
             {"clinic.smoke/records/1", 3, "medium", false}

    # A target is read as the name the model calls the tool by.
    assert called["observe"] == [%{"type" => "tool_called", "target" => "clinic_note_record"}]

    assert {prohibited["id"], prohibited["risk"], prohibited["hard"]} ==
             {"clinic.smoke/records/2", "high", true}
  end

  test "a case with no assertions has no criteria" do
    assert Criteria.of_case(suite(), kase([])) == []
  end

  test "each result carries the verdict, its check and the case result's status" do
    criteria =
      Criteria.of_case(
        suite(),
        kase([
          %{type: :tool_called, target: @record},
          %{type: :tool_not_called, target: @record},
          %{type: :process_transition}
        ])
      )

    results = Criteria.results(criteria, run(%{}))

    assert Enum.map(results, &{&1["verdict"], &1["check"], &1["status"]}) == [
             {"met", "passed", "passed"},
             {"not_met", "failed", "failed"},
             {"insufficient", "incomplete", "unmeasured"}
           ]

    assert Criteria.verdict(results) == "not_met"
  end

  test "with no run, nothing is met, and the case did not pass" do
    criteria = Criteria.of_case(suite(), kase([%{type: :tool_called, target: @record}]))
    results = Criteria.results(criteria, nil)

    refute Enum.any?(results, &(&1["status"] == "passed"))
    refute Criteria.verdict(results) == "met"
  end

  test "an incomplete case is unmeasured when it answered and errored when it did not" do
    assert Criteria.case_status(:passed, false) == :passed
    assert Criteria.case_status(:failed, true) == :failed
    assert Criteria.case_status(:incomplete, true) == :unmeasured
    assert Criteria.case_status(:incomplete, false) == :errored
  end

  test "an imported case passes only when every assertion did" do
    passed = %{"status" => "passed"}
    unmeasured = %{"status" => "unmeasured"}

    assert Criteria.status_of([passed], true) == :passed
    assert Criteria.status_of([passed, unmeasured], true) == :unmeasured
    assert Criteria.status_of([], true) == :unmeasured
    assert Criteria.status_of([passed], false) == :errored
    assert Criteria.status_of([%{"status" => "failed"}], false) == :failed
  end
end
