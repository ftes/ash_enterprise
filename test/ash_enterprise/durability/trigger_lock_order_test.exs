defmodule AshEnterprise.Durability.TriggerLockOrderTest do
  @moduledoc """
  A trigger's job and another writer of the same row take the tenant's audit lock and the
  row in one order. An audited write takes the lock and then the row, so a job that locked
  its row first would hold the one while it waited for the other, and the writer the
  reverse.

  The interleaving is forced: the test holds the tenant's audit lock, one writer queues for
  it, then the other does, and Postgres grants it in that order. Nothing depends on timing.

  `AshEnterprise.Platform.TriggerLocksTest` holds every trigger to the same rule.
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Decision, Invocation, Run}
  alias AshEnterprise.Repo.AdvisoryLock
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.Intake

  require Ash.Query

  setup do
    in_zone!()
    pause_queues!()
    clinic = clinic!()
    published!(clinic)
    %{clinic: clinic}
  end

  test "a person cancels a run while its sweep recovers it: the cancel stands", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    script!([{:exit, :killed}])
    {:ok, run} = start(nurse)
    assert %{failure: 1} = Oban.drain_queue(queue: :agent_runs)
    elapse_lease!(run)

    cancel = fn ->
      Execution.request_agent_run_cancel(run(run), actor: admin.actor, tenant: admin.tenant)
    end

    {person, job} = in_turn(run, cancel, job(run, Run.RecoverWorker))

    assert {:ok, %{status: :cancelled}} = person
    assert job == {:cancel, :trigger_no_longer_applies}
    assert %{status: :cancelled} = run(run)
  end

  describe "an approved call whose decision a click applies while its sweep does" do
    setup %{clinic: %{admin: admin, nurse: nurse, tenant: tenant} = clinic} do
      published!(clinic, %{}, Intake)
      lead = DailyFixtures.member!(admin, "Clinic lead", [])
      title = "SYNTHETIC: intake note #{System.unique_integer([:positive])}"

      script!([
        {:tools,
         [{"call_note", "clinic_note_record_signed_off", %{"input" => %{"title" => title}}}]}
      ])

      {:ok, run} = start(nurse, "SYNTHETIC: record the intake note.", "clinic.intake")
      Oban.drain_queue(queue: :agent_runs, with_recursion: true)
      assert [%{status: :awaiting_approval} = call] = invocations(run)

      HumanTask
      |> Ash.Query.filter(subject_id == ^call.id)
      |> Ash.read_one!(authorize?: false, tenant: tenant)
      |> then(
        &Ash.ActionInput.for_action(HumanTask, :approve, %{record_id: &1.id},
          actor: DailyFixtures.actor(lead.user),
          tenant: tenant
        )
      )
      |> Ash.run_action!()

      %{call: call, click: fn -> Decision.apply_now(call, oban(tenant)) end}
    end

    test "the click first: it applies, and the job finds nothing to do", ctx do
      {click, job} = in_turn(ctx.call, ctx.click, job(ctx.call, Invocation.ApplyDecisionWorker))

      assert {:ok, %{status: :ready}} = click
      assert job == {:cancel, :trigger_no_longer_applies}
    end

    test "the job first: it applies, and the click answers with the applied row", ctx do
      {job, click} = in_turn(ctx.call, job(ctx.call, Invocation.ApplyDecisionWorker), ctx.click)

      assert {:ok, %{status: :ready}} = job
      assert {:ok, %{status: :ready}} = click
    end
  end

  defp job(row, worker) do
    job = %Oban.Job{
      args: %{"primary_key" => %{"id" => row.id}, "tenant" => row.organization_id},
      attempt: 1,
      max_attempts: 3
    }

    fn -> worker.perform(job) end
  end

  # Holds the tenant's audit lock until `first`, then `second`, wait for it.
  defp in_turn(row, first, second) do
    test_pid = self()

    holder =
      Task.async(fn ->
        Repo.transaction(fn ->
          AdvisoryLock.xact_lock_audit_log!(Run, row.organization_id)
          send(test_pid, :holding_audit_lock)

          receive do
            :release -> :ok
          end
        end)
      end)

    assert_receive :holding_audit_lock, 10_000
    first = Task.async(first)
    await_advisory_waiters(1)
    second = Task.async(second)
    await_advisory_waiters(2)
    send(holder.pid, :release)

    assert {:ok, :ok} = Task.await(holder, 20_000)
    {Task.await(first, 20_000), Task.await(second, 20_000)}
  end
end
