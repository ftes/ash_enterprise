defmodule AshEnterprise.Execution.Missions.BoardTest do
  @moduledoc """
  The missions as a person reads them (`AshEnterprise.Execution.Missions.Board`), from this
  application's own rows: what they may not see is said to be hidden, and an unknown is never
  a pass. What each recorded verdict means is tested in
  `AshEnterprise.Execution.Missions.ReadingTest`.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Missions
  import AshEnterprise.Test.Execution.Runs, except: [journal: 1]

  require Ash.Query

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Invocation, Mission, MissionCriterion, MissionEvent}
  alias AshEnterprise.Execution.{MissionReading, Run, Step}
  alias AshEnterprise.Execution.Missions.Board
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.Authority

  setup do
    in_zone!()
    clinic = clinic!()
    version = published!(clinic)
    Authority.start_grant!(clinic.admin, clinic.admin, agent())
    %{admin: clinic.admin, nurse: clinic.nurse, version: version}
  end

  defp as(person), do: [actor: person.actor, tenant: person.tenant]

  defp board(mission, person) do
    {:ok, board} = Board.one(mission.id, as(person))
    board
  end

  defp why(board), do: Enum.map(board.criteria, &{&1.state, &1.why})

  defp reader(admin, resources) do
    grants = Enum.map(resources, &{&1, :read, :global})
    DailyFixtures.member!(admin, "Reader #{System.unique_integer([:positive])}", grants)
  end

  defp rows(resource, mission, person) do
    resource
    |> Ash.Query.filter(mission_id == ^mission.id)
    |> Ash.Query.sort(:position)
    |> Ash.read!(as(person))
  end

  describe "an unknown is never a pass" do
    test "no verdict yet, none that can be read, not measured, failed to compute", ctx do
      %{admin: admin, version: version} = ctx
      criteria = [criterion("a"), judged("b")]

      # Missing: nothing was started, and then nothing was checked yet.
      mission = mission!(admin, version, criteria)
      assert board(mission, admin).standing == :not_started
      assert why(board(mission, admin)) == [{:unknown, :no_run}, {:unknown, :no_run}]

      run = start!(admin, mission)

      assert %{standing: :at_work} = started = board(mission, admin)
      assert why(started) == [{:unknown, :not_checked_yet}, {:unknown, :not_checked_yet}]

      # Cannot be read: what is stored is no verdict.
      Ash.Seed.update!(run, %{status: :completed, verdict: %{"criteria" => "met"}})
      assert %{standing: :ended_unknown} = broken = board(mission, admin)
      assert why(broken) == [{:unknown, :unread}, {:unknown, :unread}]

      # Not measured: the check stopped before it.
      ended!(run, mission, %{"a" => "not_met"}, status: :failed, error_code: "criteria_not_met")
      assert %{standing: :not_met} = stopped = board(mission, admin)
      assert why(stopped) == [{:not_met, nil}, {:unknown, :not_reached}]

      # Failed to compute.
      ended!(run, mission, %{"a" => "met", "b" => {"insufficient", ["the check raised: boom"]}})
      assert %{standing: :ended_unknown} = raised = board(mission, admin)
      assert why(raised) == [{:met, nil}, {:unknown, :not_settled}]

      # Each time the count of the mission says how many are not known.
      assert [%{criteria_count: "1 of 2 criteria met, 1 not known"}] =
               MissionReading |> Ash.Query.filter(id == ^mission.id) |> Ash.read!(as(admin))
    end

    test "a run the reader may not see is hidden, and not a mission with no run", ctx do
      %{admin: admin, version: version} = ctx
      mission = mission!(admin, version, [criterion("a")])
      run = start!(admin, mission)
      ended!(run, mission, %{"a" => "met"})

      assert board(mission, admin).standing == :met

      reader = reader(admin, [Mission])
      assert %{standing: :hidden, seen: :hidden} = hidden = board(mission, reader)
      assert why(hidden) == [{:unknown, :run_hidden}]

      assert [%{hidden?: true, run_id: nil, run_href: nil, started_at: nil} = shown] =
               MissionReading |> Ash.Query.filter(id == ^mission.id) |> Ash.read!(as(reader))

      assert shown.criteria_count == "0 of 1 criterion met, 1 not known"
      assert rows(MissionEvent, mission, reader) == []
    end

    test "a verdict that rests on what the reader may not see is not counted", ctx do
      %{admin: admin, version: version} = ctx

      mission =
        mission!(admin, version, [
          criterion("a", %{
            "observe" => [%{"type" => "tool_called", "target" => "clinic_note_record"}]
          })
        ])

      script!([
        {:tools, [record_call("c1", "SYNTHETIC: mission note")]},
        {:text, ~s({"done": true})}
      ])

      run = start!(admin, mission)

      for _round <- 1..3 do
        Oban.drain_queue(queue: :agent_runs)
        Oban.drain_queue(queue: :execution)
      end

      assert %{status: :completed, verdict: %{"verdict" => "met"}} = run(run)
      assert %{standing: :met, criteria: [%{state: :met}]} = board(mission, admin)

      every = [Mission, Run, Step, Invocation]
      assert board(mission, reader(admin, every)).standing == :met

      for unseen <- [Step, Invocation] do
        reader = reader(admin, every -- [unseen])
        assert %{standing: :ended_unknown} = board = board(mission, reader)
        assert why(board) == [{:unknown, :evidence_hidden}]

        assert [%{mark: :unknown, met?: nil, recorded: nil, why: why}] =
                 rows(MissionCriterion, mission, reader)

        assert why =~ "hidden"
      end

      # What happened in it, oldest first.
      events = rows(MissionEvent, mission, admin)
      assert [%{what: "Run of " <> _} | _] = events
      assert Enum.map(events, & &1.at) == events |> Enum.map(& &1.at) |> Enum.sort(DateTime)
      assert Enum.any?(events, &(&1.what =~ "Turn of the model"))
    end

    test "a result a person accepts ends the mission and meets no criterion", ctx do
      %{admin: admin, version: version} = ctx
      mission = mission!(admin, version, [judged("a")])
      script!([{:text, ~s({"done": true})}])
      run = start!(admin, mission)
      Oban.drain_queue(queue: :agent_runs)

      assert %{standing: :waiting} = board(mission, admin)

      assert [%{waiting?: true, waits_for: "A review of its result"}] =
               MissionReading |> Ash.Query.filter(id == ^mission.id) |> Ash.read!(as(admin))

      Execution.decide_agent_run!(run(run), :accept, as(admin))
      assert %{standing: :accepted} = accepted = board(mission, admin)
      assert why(accepted) == [{:unknown, :not_settled}]
    end
  end

  describe "the newest run" do
    test "is the one a mission is judged on, also where the reader may not see it", ctx do
      %{admin: admin, version: version} = ctx
      mission = mission!(admin, version, [criterion("a")])

      first = admin |> start!(mission) |> ended!(mission, %{"a" => "met"})
      assert board(mission, admin).standing == :met

      second = start!(admin, mission)
      assert %{standing: :at_work, seen: {:run, %{id: id}, _}} = board(mission, admin)
      assert id == second.id

      # A shadow run stands beside the work, and is no answer of the mission's.
      Ash.Seed.update!(second, %{mode: :shadow})
      assert {:run, %{id: shown}, _} = board(mission, admin).seen
      assert shown == first.id
    end

    test "a change to the criteria puts its verdicts out of date", ctx do
      %{admin: admin, version: version} = ctx
      mission = mission!(admin, version, [criterion("a")])
      admin |> start!(mission) |> ended!(mission, %{"a" => "met"})

      changed = [criterion("a", %{"wording" => "SYNTHETIC: something else"})]

      Execution.revise_mission!(
        mission,
        %{criteria: changed, criteria_lock: Execution.Missions.criteria_lock(changed)},
        as(admin)
      )

      assert %{standing: :needs_approval} = revised = board(mission, admin)
      assert why(revised) == [{:stale, :criteria_changed}]
    end
  end

  describe "the list" do
    test "holds what the reader may read, what waits for a person first", ctx do
      %{admin: admin, version: version, nurse: nurse} = ctx
      draft = mission!(admin, version, [criterion("a")], approve?: false, goal: "SYNTHETIC: 1")
      ready = mission!(admin, version, [criterion("a")], goal: "SYNTHETIC: 2")

      # The case of a suite is read where its suite is.
      mission!(admin, version, [criterion("a")], goal: "quality:synthetic/1")

      assert [
               %{
                 goal: "SYNTHETIC: 1",
                 standing: :needs_approval,
                 waits_for: "A person's approval"
               },
               %{goal: "SYNTHETIC: 2", standing: :not_started, waits_for: nil, more?: false}
             ] = MissionReading |> Ash.Query.sort(:position) |> Ash.read!(as(admin))

      # Somebody else's, in this organization and in another.
      other = DailyFixtures.tenant!()

      for person <- [nurse, other], mission <- [draft, ready] do
        assert Ash.read!(MissionReading, as(person)) == []
        assert Board.one(mission.id, as(person)) == {:error, :not_found}
        assert rows(MissionCriterion, mission, person) == []
        assert rows(MissionEvent, mission, person) == []
      end

      assert Board.one(Ash.UUID.generate(), as(admin)) == {:error, :not_found}
      assert Board.one("not-an-id", as(admin)) == {:error, :not_found}
    end
  end
end
