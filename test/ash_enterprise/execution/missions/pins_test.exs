defmodule AshEnterprise.Execution.Missions.PinsTest do
  @moduledoc """
  What an approval of a mission records of the host (`AshAgent.Mission.Pins`): the commit
  this deployment runs, the active policy bundle and the suites run against the mission's
  agent. A mission whose pins moved after approval needs a new approval.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Execution.Missions.Pins

  @commit String.duplicate("a1", 20)

  setup do
    in_zone!()
    clinic = clinic!()
    version = published!(clinic)
    previous = Application.get_env(:ash_enterprise, :deployment_commit)
    Application.delete_env(:ash_enterprise, :deployment_commit)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:ash_enterprise, :deployment_commit)
        commit -> Application.put_env(:ash_enterprise, :deployment_commit, commit)
      end
    end)

    %{clinic: clinic, version: version}
  end

  defp define!(%{clinic: %{admin: admin}, version: version}) do
    criteria = [
      %{
        "id" => "c1",
        "version" => 1,
        "wording" => "SYNTHETIC",
        "observe" => [%{"type" => "max_steps", "limit" => 4}]
      }
    ]

    Execution.define_mission!(
      %{
        goal_item: "clinic/record-a-note",
        write_scope: %{"actions" => ["AshEnterprise.Test.Execution.ClinicNote.record"]},
        criteria: criteria,
        criteria_lock: Missions.criteria_lock(criteria),
        agent_key: agent(),
        agent_version_id: version.id
      },
      actor: admin.actor,
      tenant: admin.tenant
    )
  end

  defp approve!(%{clinic: %{admin: admin}}, mission),
    do:
      Execution.approve_mission!(mission, Approval.shown_digest(mission),
        actor: admin.actor,
        tenant: admin.tenant
      )

  test "a deployment that names no commit records nil, and the digest is as it was", ctx do
    mission = define!(ctx)

    assert %{code_revision: nil, policy_version: nil, evaluator_suite: nil} =
             Pins.current(mission)

    assert Approval.shown_digest(mission) == Approval.digest(mission)

    approved = approve!(ctx, mission)

    assert {approved.code_revision, approved.policy_version, approved.evaluator_suite} ==
             {nil, nil, nil}

    assert Approval.current?(approved)
  end

  test "approving records the commit the deployment runs", ctx do
    Application.put_env(:ash_enterprise, :deployment_commit, @commit)
    mission = define!(ctx)

    refute Approval.shown_digest(mission) == Approval.digest(mission)

    approved = approve!(ctx, mission)
    assert approved.code_revision == @commit
    assert Approval.current?(approved)
  end

  test "a digest shown before the commit moved is refused", ctx do
    Application.put_env(:ash_enterprise, :deployment_commit, @commit)
    mission = define!(ctx)
    shown = Approval.shown_digest(mission)

    Application.put_env(:ash_enterprise, :deployment_commit, String.duplicate("b2", 20))

    assert {:error, _stale} =
             Execution.approve_mission(mission, shown,
               actor: ctx.clinic.admin.actor,
               tenant: ctx.clinic.admin.tenant
             )
  end

  test "an approved mission needs a new approval once the commit moves", ctx do
    Application.put_env(:ash_enterprise, :deployment_commit, @commit)
    approved = ctx |> define!() |> then(&approve!(ctx, &1))
    assert Approval.current?(approved)

    Application.put_env(:ash_enterprise, :deployment_commit, String.duplicate("b2", 20))
    refute Approval.current?(approved)
  end

  test "a blank commit is not a commit" do
    Application.put_env(:ash_enterprise, :deployment_commit, "")
    assert Pins.code_revision() == nil
    Application.delete_env(:ash_enterprise, :deployment_commit)
  end

  test "with no tenant or agent the policy and evaluator answers are nil" do
    assert Pins.policy_version(nil) == nil
    assert Pins.evaluator_suite(nil, Ash.UUID.generate()) == nil
    assert Pins.evaluator_suite("agent", nil) == nil
  end

  test "an organization with no active bundle and an agent with no suite run answer nil", ctx do
    tenant = ctx.clinic.admin.tenant
    assert Pins.policy_version(tenant) == nil
    assert Pins.evaluator_suite(agent(), tenant) == nil
  end
end
