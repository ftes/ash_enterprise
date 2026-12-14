defmodule AshEnterprise.Durability.RunStepClaimTest do
  @moduledoc """
  Two jobs can start one step of an agent run, and one of them takes it (ADR 0056).

  A run's `:step` job is the only one until it starts, not until it ends, because a step that
  leaves the run queued enqueues the next from inside its own job. So a sweep that lands
  after a job started and before it claimed the run adds a second job for the same step. The
  claim decides: the second to claim ends before it calls the model or asks for a tool.

  Each test stops the first job at one such moment (`AshEnterprise.Durability.Gate`), runs
  the sweep and the job it adds to their end, and lets the first go on.
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Durability.Gate
  alias AshEnterprise.Execution.Run
  alias AshEnterprise.Execution.Run.{StepScheduler, StepWorker}

  setup do
    in_zone!()
    pause_queues!()
    clinic = clinic!()
    published!(clinic)

    # One step: the model asks for one tool. Any second call of the model would take the
    # second reply and complete the run.
    script!([
      {:tools, [record_call("call_a", "SYNTHETIC: chase the lab")]},
      {:text, ~s({"recorded": 1})}
    ])

    {:ok, run} = start(clinic.nurse)
    on_exit(fn -> :telemetry.list_handlers([]) |> Enum.each(&detach_gate/1) end)
    %{run: run}
  end

  defp detach_gate(%{id: {Gate, _name} = id}), do: :telemetry.detach(id)
  defp detach_gate(_handler), do: :ok

  test "a sweep after the job started and before it read the run", %{run: run} do
    stopped_at(
      {:started, [:oban, :job, :start], %{worker: inspect(StepWorker)}},
      run
    )
  end

  test "a sweep after the job read the run and before it claimed it", %{run: run} do
    stopped_at(
      {:read, [:ash, Ash.Domain.Info.short_name(AshEnterprise.Execution), :read, :stop],
       %{resource: Run}},
      run
    )
  end

  defp stopped_at({name, _event, _match} = moment, run) do
    assert [first] = step_jobs(run)
    subscribe_jobs()
    :ok = Gate.open([moment])
    slow = Task.async(fn -> Oban.drain_queue(queue: :agent_runs) end)
    assert Gate.next() == name
    :ok = Gate.close()

    # The first job has started and has claimed nothing, so the sweep adds a second one.
    assert run(run).lease_epoch == 0
    assert step_jobs(run) == []
    assert :ok = StepScheduler.perform(%Oban.Job{args: %{}})
    assert [second] = step_jobs(run)
    assert second.id != first.id

    # The second takes the step.
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :agent_runs)
    taken = run(run)
    assert %{status: :waiting, blocked_on: :tools, lease_epoch: 1} = taken

    # The first goes on, and ends having done nothing.
    :ok = Gate.release()
    assert %{success: 1, failure: 0} = Task.await(slow)
    await_job(first.id, :success)

    assert run(run) |> Map.take([:status, :lease_epoch, :step_seq, :version_number]) ==
             Map.take(taken, [:status, :lease_epoch, :step_seq, :version_number])

    assert model_calls(run) == [{"run:#{run.id}:1", :ok}]
    assert [%{status: :ready}] = invocations(run)
  end
end
