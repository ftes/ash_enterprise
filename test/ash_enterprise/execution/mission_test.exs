defmodule AshEnterprise.Execution.MissionTest do
  @moduledoc """
  Missions (ADR 0089) in this application: a person defines and approves one, a run
  started under it is done when `AshEnterprise.Execution.Missions.DoneCondition` finds its
  criteria met, and the evidence it reads is the run's own rows
  (`AshEnterprise.Execution.Missions.AgentRuns`).
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Execution.Missions.{AgentRuns, Journeys}
  alias AshEnterprise.Test.Execution.Authority

  @tool "clinic_note_record"
  @may_record %{"actions" => ["AshEnterprise.Test.Execution.ClinicNote.record"]}

  setup do
    in_zone!()
    clinic = clinic!()
    version = published!(clinic)
    Authority.start_grant!(clinic.admin, clinic.admin, agent())
    %{clinic: clinic, version: version}
  end

  defp criterion(id, observe),
    do: %{"id" => id, "version" => 1, "wording" => id, "observe" => List.wrap(observe)}

  defp mission!(ctx, criteria, approve? \\ true, scope \\ @may_record)

  defp mission!(%{clinic: %{admin: admin}, version: version}, criteria, approve?, scope) do
    mission =
      Execution.define_mission!(
        %{
          goal_item: "clinic/record-a-note",
          write_scope: scope,
          criteria: criteria,
          criteria_lock: Missions.criteria_lock(criteria),
          agent_key: agent(),
          agent_version_id: version.id
        },
        actor: admin.actor,
        tenant: admin.tenant
      )

    if approve?,
      do:
        Execution.approve_mission!(mission, Approval.shown_digest(mission),
          actor: admin.actor,
          tenant: admin.tenant
        ),
      else: mission
  end

  defp start_under!(%{clinic: %{admin: admin}}, mission) do
    Execution.start_agent_run!(
      agent(),
      "SYNTHETIC: record the panel.",
      %{mission_id: mission.id},
      actor: admin.actor,
      tenant: admin.tenant
    )
  end

  defp drive!(run) do
    for _round <- 1..5 do
      Oban.drain_queue(queue: :agent_runs)
      Oban.drain_queue(queue: :execution)
    end

    run(run)
  end

  test "a run is not offered a call outside its mission's scope, and writes nothing", ctx do
    criteria = [criterion("few-steps", %{"type" => "max_steps", "limit" => 4})]
    mission = mission!(ctx, criteria, true, %{"actions" => []})

    script!([
      {:tools, [record_call("note", "SYNTHETIC: mission note")]},
      {:text, ~s({"done": true})}
    ])

    run = ctx |> start_under!(mission) |> drive!()

    {:ok, evidence} = AgentRuns.evidence(run, tenant: run.organization_id)
    assert evidence.records == []
    assert [%{"name" => @tool}] = evidence.tool_calls

    %{admin: admin} = ctx.clinic
    as = [actor: admin.actor, tenant: admin.tenant]
    steps = Execution.list_agent_steps!([query: [filter: [run_id: run.id]], load: [:parts]] ++ as)
    assert inspect(Enum.map(steps, & &1.parts)) =~ "this tool is not offered"
  end

  test "a run whose criteria are met completes, with its verdict recorded", ctx do
    criteria = [
      criterion("calls-record", %{"type" => "tool_called", "target" => @tool}),
      criterion("few-steps", %{"type" => "max_steps", "limit" => 4})
    ]

    mission = mission!(ctx, criteria)
    assert mission.status == :approved
    assert mission.owner_id == ctx.clinic.admin.user.id

    script!([
      {:tools, [record_call("note", "SYNTHETIC: mission note")]},
      {:text, ~s({"done": true})}
    ])

    run = ctx |> start_under!(mission) |> drive!()

    assert {run.status, run.mission_id, run.criteria_lock} ==
             {:completed, mission.id, mission.criteria_lock}

    assert run.verdict["verdict"] == "met"
    assert Enum.map(run.verdict["criteria"], & &1["verdict"]) == ["met", "met"]

    # The evidence names the write the run's call made, from the audit log.
    {:ok, evidence} = AgentRuns.evidence(run, tenant: run.organization_id)
    assert evidence.status == "completed"
    assert [%{"name" => @tool}] = evidence.tool_calls

    assert Enum.any?(
             evidence.records,
             &(&1["resource"] == "AshEnterprise.Test.Execution.ClinicNote" and
                 &1["action"] == "record")
           )
  end

  test "a run that does not meet them is given a repair turn, then fails", ctx do
    mission =
      mission!(ctx, [criterion("no-note", %{"type" => "tool_not_called", "target" => @tool})])

    script!([
      {:tools, [record_call("note", "SYNTHETIC: unwanted note")]},
      {:text, ~s({"done": true})},
      {:text, ~s({"done": true})}
    ])

    run = ctx |> start_under!(mission) |> drive!()

    assert {run.status, run.error_code} == {:failed, "criteria_not_met"}
    assert run.verdict["verdict"] == "not_met"
  end

  test "a criterion nothing observes waits on a person, who decides it", ctx do
    mission =
      mission!(ctx, [%{"id" => "reads-well", "version" => 1, "wording" => "The note reads well"}])

    script!([{:text, ~s({"done": true})}])

    run = ctx |> start_under!(mission) |> drive!()
    assert {run.status, run.blocked_on} == {:waiting, :review}
    assert run.verdict["verdict"] == "insufficient"

    %{admin: admin} = ctx.clinic
    decided = Execution.decide_agent_run!(run, :accept, actor: admin.actor, tenant: admin.tenant)
    assert decided.status == :completed
  end

  test "no run starts under a mission nobody approved", ctx do
    mission =
      mission!(
        ctx,
        [criterion("calls-record", %{"type" => "tool_called", "target" => @tool})],
        false
      )

    assert mission.status == :draft

    %{admin: admin} = ctx.clinic

    assert {:error, %Ash.Error.Invalid{}} =
             Execution.start_agent_run(agent(), "SYNTHETIC: x", %{mission_id: mission.id},
               actor: admin.actor,
               tenant: admin.tenant
             )
  end

  test "only a person approves a mission", ctx do
    mission =
      mission!(
        ctx,
        [criterion("calls-record", %{"type" => "tool_called", "target" => @tool})],
        false
      )

    assert {:error, %Ash.Error.Forbidden{}} =
             Execution.approve_mission(
               mission,
               Approval.shown_digest(mission),
               oban(mission.organization_id)
             )
  end

  describe "the journeys stage" do
    test "a journey nobody declares is not met; one with no approved run is insufficient", %{} do
      assert Journeys.verdict(%{"journey" => "no-such-journey"})["verdict"] == "not_met"

      {:ok, declared} = AshJourneys.Lock.declared()
      [id | _] = Map.keys(declared)
      root = Path.join(System.tmp_dir!(), "missions-#{System.unique_integer([:positive])}")
      File.mkdir_p!(root)
      on_exit(fn -> File.rm_rf!(root) end)

      assert %{"verdict" => "insufficient", "reasons" => [_ | _]} =
               Journeys.verdict(%{"journey" => id}, root: root)
    end
  end

  describe "the check (ADR 0079)" do
    test "met and attested pass, not_met fails, anything else is incomplete" do
      assert Enum.map(~w(met attested not_met insufficient review), &Missions.check/1) ==
               [:passed, :passed, :failed, :incomplete, :incomplete]
    end

    test "the criteria lock does not depend on their order, and changes with their wording" do
      a = criterion("a", %{"type" => "max_steps", "limit" => 1})
      b = criterion("b", %{"type" => "max_steps", "limit" => 2})

      assert Missions.criteria_lock([a, b]) == Missions.criteria_lock([b, a])

      refute Missions.criteria_lock([a, b]) ==
               Missions.criteria_lock([%{a | "wording" => "x"}, b])
    end
  end
end
