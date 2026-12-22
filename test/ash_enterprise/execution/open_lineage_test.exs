defmodule AshEnterprise.Execution.OpenLineageTest do
  @moduledoc """
  The agent runs' OpenLineage events (AEG-114): a run's create is a `START`, its
  run-ending writes are exactly one terminal event, a delegated child names its
  parent run and that run's agent key, a run under a mission carries the digest the
  approval bound as a structural facet, nothing emits while the flag is off, and a
  raising emitter never fails the run. The events reach the lineage store through
  `AshEnterprise.Lineage.AgentEmitter`, where the Mermaid view and the Cytoscape
  DAG read them.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.Execution.Runs
  import AshEnterprise.Test.LineageFixtures, only: [inline_store!: 0]

  require Ash.Query

  alias AshAgent.Mission.Approval
  alias AshAgent.OpenLineage
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Lineage.JobRun
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Test.Execution.Authority

  @read_target "AshEnterprise.Test.Execution.ClinicNote.record"

  setup do
    in_zone!()
    clinic = clinic!()
    version = published!(clinic)

    on_exit(fn ->
      Application.delete_env(:ash_agent, :open_lineage)
      Application.delete_env(:ash_agent, :open_lineage_run_facets)
    end)

    Application.delete_env(:ash_agent, :open_lineage)
    Application.delete_env(:ash_agent, :open_lineage_run_facets)

    %{clinic: clinic, version: version}
  end

  def capture(pid, event), do: send(pid, {:lineage, event})

  defp capture_emitter!,
    do: Application.put_env(:ash_agent, :open_lineage, {__MODULE__, :capture, [self()]})

  # The host's facet provider beside a capturing sink: the package asks the
  # provider for each event's run facets and merges them itself.
  defp capture_with_facets! do
    capture_emitter!()

    Application.put_env(
      :ash_agent,
      :open_lineage_run_facets,
      AshEnterprise.Lineage.AgentEmitter
    )
  end

  defp events(acc \\ []) do
    receive do
      {:lineage, event} -> events([event | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp one_event do
    assert [event] = events()
    event
  end

  describe "the flag off by default" do
    test "no emitter is wired and a run runs and completes without emitting anything",
         %{clinic: %{nurse: nurse}} do
      refute OpenLineage.configured?()

      script!([{:text, ~s({"recorded": 0})}])
      {:ok, run} = start(nurse)
      assert %{success: 1} = Oban.drain_queue(queue: :agent_runs)

      assert run(run).status == :completed
      assert events() == []
    end
  end

  describe "with the emitter wired" do
    setup %{clinic: _clinic} do
      capture_emitter!()
      :ok
    end

    test "a run's create is a START naming the agent as the job",
         %{clinic: %{nurse: nurse}} do
      script!([{:text, ~s({"recorded": 0})}])
      {:ok, run} = start(nurse)

      assert event = one_event()
      assert event["eventType"] == "START"
      assert event["run"]["runId"] == run.id

      assert event["job"] == %{
               "namespace" => OpenLineage.namespace(),
               "name" => agent(),
               "facets" => %{}
             }

      assert event["schemaURL"] == OpenLineage.schema_url()
    end

    test "completion emits exactly one terminal event, with the run's declared targets as datasets",
         %{clinic: %{nurse: nurse}} do
      script!([
        {:tools, [record_call("call_lab", "SYNTHETIC: call the lab")]},
        {:text, ~s({"recorded": 1})}
      ])

      {:ok, run} = start(nurse)
      assert %{success: 1} = Oban.drain_queue(queue: :agent_runs)
      assert %{failure: 0} = Oban.drain_queue(queue: :execution)
      assert %{success: 1} = Oban.drain_queue(queue: :agent_runs)

      assert run(run).status == :completed

      terminal = events() |> Enum.filter(&(&1["eventType"] in ["COMPLETE", "FAIL"]))

      assert [%{"eventType" => "COMPLETE"} = event] = terminal
      assert event["run"]["runId"] == run.id
      assert [%{"namespace" => ns, "name" => @read_target, "facets" => %{}}] = event["outputs"]
      assert ns == OpenLineage.namespace()
      assert event["inputs"] == []
    end

    test "a delegated child run's START carries the parent facet naming the parent's agent key",
         %{clinic: %{nurse: nurse, tenant: tenant}} do
      script!([{:text, ~s({"recorded": 0})}])
      {:ok, parent} = start(nurse)
      assert %{"eventType" => "START"} = one_event()

      {:ok, invitation} =
        Execution.request_invocation(
          %{
            target: @read_target,
            args: %{"title" => "SYNTHETIC: the child's note"},
            invocation_key: "test:child-#{System.unique_integer([:positive])}",
            parent: %{run_id: parent.id, step_seq: 1, tool_call_id: "call_child"}
          },
          actor: nurse.actor,
          tenant: tenant
        )

      {:ok, child} =
        Execution.start_agent_run(agent(), "SYNTHETIC: a child run",
          actor: nurse.actor,
          tenant: tenant,
          context: %{ash_agent: %{invocation_id: invitation.id}}
        )

      assert event = one_event()
      assert event["eventType"] == "START"
      assert event["run"]["runId"] == child.id

      assert %{"parent" => facet} = event["run"]["facets"]
      assert facet["run"] == %{"runId" => parent.id}
      assert facet["job"]["namespace"] == OpenLineage.namespace()
      assert facet["job"]["name"] == agent()
      assert facet["_producer"] == OpenLineage.producer()
    end

    test "an emitter that raises does not fail the run",
         %{clinic: %{nurse: nurse}} do
      Application.put_env(:ash_agent, :open_lineage, fn _event -> raise "boom" end)

      script!([{:text, ~s({"recorded": 0})}])
      {:ok, run} = start(nurse)
      assert %{success: 1} = Oban.drain_queue(queue: :agent_runs)

      assert run(run).status == :completed
    end
  end

  describe "the host emitter and the lineage store" do
    setup do
      inline_store!()
      Application.put_env(:ash_agent, :open_lineage, AshEnterprise.Lineage.AgentEmitter)
      :ok
    end

    test "a run is a job run in the store, under its agent's job",
         %{clinic: %{nurse: nurse}} do
      # An agent run's event carries no tenant: the recorder places it under the
      # platform organization.
      platform = Seeder.seed_platform_organization()

      script!([{:text, ~s({"recorded": 0})}])
      {:ok, run} = start(nurse)

      assert [job_run] =
               JobRun
               |> Ash.Query.filter(run_id == ^run.id)
               |> Ash.read!(authorize?: false, tenant: platform.id)

      assert {job_run.job_namespace, job_run.job_name} == {OpenLineage.namespace(), agent()}

      # The job node the Mermaid view and the Cytoscape DAG derive from
      # (`AshEnterprise.Lineage.Graph.derive/1` reads these rows).
      assert [%AshEnterprise.Lineage.Job{} = job] =
               AshEnterprise.Lineage.Job
               |> Ash.Query.filter(namespace == ^OpenLineage.namespace() and name == ^agent())
               |> Ash.read!(authorize?: false, tenant: platform.id)

      assert job.last_state == :running
    end
  end

  describe "the mission facet on a run under a mission" do
    setup do
      capture_with_facets!()
      :ok
    end

    test "a mission run's START carries the criteria lock as a structural facet",
         %{clinic: %{admin: admin, tenant: tenant}, version: version} do
      Authority.start_grant!(admin, admin, agent())

      criteria = [%{"id" => "c1", "version" => 1, "wording" => "c1", "observe" => []}]

      mission =
        Execution.define_mission!(
          %{
            goal_item: "clinic/record-a-note",
            criteria: criteria,
            criteria_lock: Missions.criteria_lock(criteria),
            agent_key: agent(),
            agent_version_id: version.id
          },
          actor: admin.actor,
          tenant: tenant
        )

      Execution.approve_mission!(mission, Approval.shown_digest(mission),
        actor: admin.actor,
        tenant: tenant
      )

      script!([{:text, ~s({"recorded": 0})}])

      run =
        Execution.start_agent_run!(
          agent(),
          "SYNTHETIC: record the panel.",
          %{mission_id: mission.id},
          actor: admin.actor,
          tenant: tenant
        )

      assert %{"eventType" => "START"} = event = one_event()
      assert event["run"]["runId"] == run.id
      assert event["run"]["facets"]["mission"]["criteriaLock"] == mission.criteria_lock
    end

    test "a run under no mission carries no mission facet, with the provider wired",
         %{clinic: %{nurse: nurse}} do
      script!([{:text, ~s({"recorded": 0})}])
      {:ok, run} = start(nurse)

      assert %{"eventType" => "START"} = event = one_event()
      assert event["run"]["facets"] == %{}
      assert OpenLineage.run_facets(run) == %{}
    end
  end
end
