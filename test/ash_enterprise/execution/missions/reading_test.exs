defmodule AshEnterprise.Execution.Missions.ReadingTest do
  @moduledoc """
  What a mission's criteria come to (`AshEnterprise.Execution.Missions.Reading`): an unknown
  is never a pass, and the count says how many there are.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Execution.Missions.Reading

  @lock "lock-1"

  defp criterion(id, more \\ %{}) do
    Map.merge(
      %{"id" => id, "version" => 1, "wording" => "#{id} holds", "observe" => [%{"type" => "x"}]},
      more
    )
  end

  defp mission(criteria, more \\ %{}),
    do: Map.merge(%{criteria: criteria, criteria_lock: @lock, status: :approved}, more)

  defp entry(id, verdict, more \\ %{}),
    do: Map.merge(%{"id" => id, "version" => 1, "verdict" => verdict, "reasons" => []}, more)

  defp run(entries, more \\ %{}) do
    Map.merge(
      %{
        status: :completed,
        blocked_on: nil,
        error_code: nil,
        verdict: %{"verdict" => "met", "criteria_lock" => @lock, "criteria" => entries}
      },
      more
    )
  end

  defp read(criteria, entries, more \\ %{}),
    do: Reading.criteria(mission(criteria), {:run, run(entries, more), :seen})

  defp states(rows), do: Enum.map(rows, &{&1.state, &1.why})

  describe "unknown is never a pass" do
    test "a verdict that is missing" do
      # No run was started.
      assert [%{state: :unknown, why: :no_run, met?: nil}] =
               Reading.criteria(mission([criterion("a")]), :none)

      # The run ended and left no verdict.
      ended = run([], %{verdict: nil})

      assert [%{state: :unknown, why: :no_verdict}] =
               Reading.criteria(mission([criterion("a")]), {:run, ended, :seen})

      # An entry with no verdict in it.
      assert [{:unknown, :no_verdict}] =
               states(read([criterion("a")], [%{"id" => "a", "version" => 1}]))
    end

    test "a verdict that could not be read" do
      criteria = [criterion("a"), criterion("b")]

      assert [{:unknown, :unread}, {:unknown, :unread}] =
               states(Reading.criteria(mission(criteria), :unread))

      # What is stored is not a verdict, or not a word of the vocabulary.
      for broken <- ["met", %{"criteria" => "met"}, %{"criteria_lock" => @lock}, [1]] do
        assert [{:unknown, :unread}, {:unknown, :unread}] =
                 states(
                   Reading.criteria(mission(criteria), {:run, run([], %{verdict: broken}), :seen})
                 )
      end

      assert [{:unknown, :unread}, {:met, nil}] =
               states(read(criteria, [entry("a", "splendid"), entry("b", "met")]))

      # What it rests on could not be read.
      assert [{:unknown, :unread}] =
               states(
                 Reading.criteria(
                   mission([criterion("a")]),
                   {:run, run([entry("a", "met")]), :unread}
                 )
               )
    end

    test "a criterion that was not measured" do
      criteria = [criterion("a"), criterion("b", %{"observe" => nil})]

      # The check stops at what is not met: the judged criterion was never looked at.
      assert [{:not_met, nil}, {:unknown, :not_reached}] =
               states(read(criteria, [entry("a", "not_met")]))

      assert [{:met, nil}, {:unknown, :not_measured}] =
               states(read(criteria, [entry("a", "met")]))

      # The run has not been checked yet.
      at_work = run([], %{status: :running, verdict: nil})

      assert [{:unknown, :not_checked_yet}, {:unknown, :not_checked_yet}] =
               states(Reading.criteria(mission(criteria), {:run, at_work, :seen}))
    end

    test "a check that failed to compute" do
      assert [%{state: :unknown, why: :not_settled, recorded: ["the check raised: boom"]}] =
               read([criterion("a")], [
                 entry("a", "insufficient", %{"reasons" => ["the check raised: boom"]})
               ])

      assert [{:unknown, :not_settled}] =
               states(read([criterion("a")], [entry("a", "unreachable")]))
    end

    test "evidence the reader may not see" do
      criteria = [
        criterion("a"),
        criterion("b", %{"observe" => nil}),
        criterion("c", %{"observe" => nil, "journey" => "a-journey"})
      ]

      entries = for id <- ~w(a b c), do: entry(id, "met", %{"reasons" => ["a secret"]})

      # A journey's proof is not the run's, so nothing of it is hidden.
      assert [
               %{state: :unknown, why: :evidence_hidden, recorded: []},
               %{state: :unknown, why: :evidence_hidden, recorded: []},
               %{state: :met}
             ] = rows = Reading.criteria(mission(criteria), {:run, run(entries), :hidden})

      assert %{met: 1, unknown: 2, of: 3} = Reading.count(rows)

      assert [:run_hidden, :run_hidden, :run_hidden] =
               mission(criteria) |> Reading.criteria(:hidden) |> Enum.map(& &1.why)
    end

    test "the count says how many are unknown" do
      criteria = for id <- ~w(a b c d e f), do: criterion(id)

      rows =
        read(criteria, [
          entry("a", "met"),
          entry("b", "attested"),
          entry("c", "not_met"),
          entry("d", "insufficient"),
          entry("e", "review")
        ])

      assert %{of: 6, met: 2, not_met: 1, review: 1, unknown: 2, stale: 0} = Reading.count(rows)
      refute Reading.all_met?(rows)
      refute Reading.all_met?([])
      assert Reading.all_met?(read([criterion("a")], [entry("a", "met")]))
    end
  end

  describe "a verdict about something else" do
    test "one taken over other criteria is out of date" do
      entries = [entry("a", "met")]
      other = %{"verdict" => "met", "criteria_lock" => "lock-0", "criteria" => entries}

      assert [%{state: :stale, why: :criteria_changed, met?: nil}] =
               read([criterion("a")], entries, %{verdict: other})

      assert [{:stale, :criteria_changed}] =
               states(read([criterion("a", %{"version" => 2})], entries))
    end

    test "one taken on an answer the run went on from is out of date" do
      for more <- [
            %{status: :running},
            %{status: :queued},
            %{status: :waiting, blocked_on: :budget},
            %{status: :cancelled},
            %{status: :failed, error_code: "deadline_exceeded"}
          ] do
        assert [{:stale, :went_on}] = states(read([criterion("a")], [entry("a", "met")], more))
      end

      for more <- [
            %{status: :waiting, blocked_on: :review},
            %{status: :failed, error_code: "criteria_not_met"},
            %{status: :failed, error_code: "verdict_rejected"}
          ] do
        assert [{:met, nil}] = states(read([criterion("a")], [entry("a", "met")], more))
      end
    end

    test "two verdicts on one criterion are none" do
      assert [{:unknown, :two_verdicts}] =
               states(read([criterion("a")], [entry("a", "met"), entry("a", "not_met")]))
    end

    test "a person who accepts the result does not make a criterion met" do
      verdict = %{
        "verdict" => "insufficient",
        "criteria_lock" => @lock,
        "criteria" => [entry("a", "insufficient")],
        "decision" => %{"decision" => "accept", "note" => "fine"}
      }

      ended = run([], %{verdict: verdict})
      rows = Reading.criteria(mission([criterion("a")]), {:run, ended, :seen})

      assert [{:unknown, :not_settled}] = states(rows)
      assert Reading.standing(mission([criterion("a")]), {:run, ended, :seen}, nil) == :accepted
    end
  end

  test "a retired criterion is listed and not counted" do
    rows = read([criterion("a"), criterion("b")], [entry("a", "met"), entry("b", "retired")])
    assert [{:met, nil}, {:retired, nil}] = states(rows)
    assert %{of: 1, met: 1} = Reading.count(rows)
    assert Reading.all_met?(rows)
  end
end
