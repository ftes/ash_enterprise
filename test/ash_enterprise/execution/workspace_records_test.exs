defmodule AshEnterprise.Execution.WorkspaceRecordsTest do
  @moduledoc """
  A run's workspace, tool-call journal, checkpoints and objections
  (`AshEnterprise.Execution.{Workspace, ToolCall, Checkpoint, Objection}`): that machinery
  writes them, a person reads them through the run, content is sealed, and only a person
  sets an objection aside, with a reason.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Execution

  setup do
    in_zone!()
    clinic = clinic!()
    published!(clinic)
    {:ok, run} = start(clinic.nurse)
    %{clinic: clinic, run: run}
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]

  describe "Workspace" do
    test "machinery provisions it for a run, and it goes creating, ready, torn down", %{
      clinic: clinic,
      run: run
    } do
      ws =
        Execution.provision_workspace!(
          %{run_id: run.id, path: "/work/a", base: "main", lease: "l1"},
          oban(run.organization_id)
        )

      assert {ws.status, ws.owner_id} == {:creating, clinic.nurse.user.id}

      ws = Execution.mark_workspace_ready!(ws, %{}, oban(run.organization_id))
      assert ws.status == :ready
      ws = Execution.tear_down_workspace!(ws, %{}, oban(run.organization_id))
      assert ws.status == :torn_down
      assert {:error, _} = Execution.tear_down_workspace(ws, %{}, oban(run.organization_id))
    end

    test "a workspace that names neither a run nor a mission is refused", %{run: run} do
      assert {:error, _} =
               Execution.provision_workspace(%{path: "/work/b"}, oban(run.organization_id))
    end

    test "a person cannot say a checkout exists", %{clinic: clinic} do
      assert {:error, _} = Execution.provision_workspace(%{path: "/work/c"}, as(clinic.admin))
    end

    test "the person who started the run reads it, another does not", %{clinic: clinic, run: run} do
      Execution.provision_workspace!(
        %{run_id: run.id, path: "/work/d"},
        oban(run.organization_id)
      )

      assert [_] = Execution.list_workspaces!(as(clinic.nurse))
      stranger = AshEnterprise.Test.AssistantFixtures.colleague!(clinic.admin, [])
      assert [] = Execution.list_workspaces!(as(stranger))
    end
  end

  describe "ToolCall" do
    test "machinery journals a call, its args and result are sealed", %{run: run} do
      call =
        Execution.record_tool_call!(
          %{
            run_id: run.id,
            seq: 1,
            tool: "read_file",
            args: %{"path" => "a.ex"},
            result: "SYNTHETIC: body"
          },
          oban(run.organization_id)
        )

      assert call.status == :ok

      %{rows: [[args, result]]} =
        AshEnterprise.Repo.query!(
          "select encrypted_args, encrypted_result from exec_agent_tool_calls where id = $1",
          [Ecto.UUID.dump!(call.id)]
        )

      refute args =~ "a.ex"
      refute result =~ "SYNTHETIC"
    end

    test "a call that names no run, or the same seq twice, is refused", %{run: run} do
      opts = oban(run.organization_id)
      assert {:error, _} = Execution.record_tool_call(%{seq: 1, tool: "t"}, opts)
      attrs = %{run_id: run.id, seq: 1, tool: "t"}
      assert {:ok, _} = Execution.record_tool_call(attrs, opts)
      assert {:error, _} = Execution.record_tool_call(attrs, opts)
    end
  end

  describe "Checkpoint" do
    test "restarts are countable, and the fields are sealed", %{run: run} do
      opts = oban(run.organization_id)

      for {seq, kind} <- [{1, :progress}, {2, :restart}] do
        Execution.record_checkpoint!(
          %{run_id: run.id, seq: seq, kind: kind, goal: "SYNTHETIC: g", next_action: "go"},
          opts
        )
      end

      rows = Execution.list_checkpoints!(opts)
      assert Enum.count(rows, &(&1.kind == :restart)) == 1

      %{rows: [[goal | _]]} =
        AshEnterprise.Repo.query!("select encrypted_goal from exec_agent_checkpoints limit 1")

      refute goal =~ "SYNTHETIC"
    end
  end

  describe "Objection" do
    defp raise!(run),
      do:
        Execution.raise_objection!(
          %{run_id: run.id, gate: "dsl_file", severity: :block, path: "lib/a.ex"},
          oban(run.organization_id)
        )

    test "machinery raises and heeds it", %{run: run} do
      o = raise!(run)
      assert o.status == :open
      o = Execution.heed_objection!(o, %{}, oban(run.organization_id))
      assert o.status == :heeded
    end

    test "a person with the grant sets it aside with a reason, recorded as theirs", %{
      clinic: clinic,
      run: run
    } do
      o = raise!(run)
      note = %{resolution_note: "SYNTHETIC: generated"}

      # The nurse holds no role that grants it; the administrator does.
      assert {:error, _} = Execution.override_objection(o, note, as(clinic.nurse))
      assert {:error, _} = Execution.override_objection(o, %{}, as(clinic.admin))

      o = Execution.override_objection!(o, note, as(clinic.admin))
      assert {o.status, o.resolved_by} == {:overridden, clinic.admin.user.id}
    end

    test "machinery cannot set one aside", %{run: run} do
      o = raise!(run)

      assert {:error, _} =
               Execution.override_objection(
                 o,
                 %{resolution_note: "SYNTHETIC: x"},
                 oban(run.organization_id)
               )
    end
  end
end
