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
  import Ecto.Query, only: [from: 2]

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

    # The first job has started and has claimed nothing, so the sweep adds a second one. The
    # queue's own sweep may have done so already: one the cron added, started before the queue
    # paused. The worker is unique per run while a job waits, so there is one either way.
    assert run(run).lease_epoch == 0
    refute Enum.any?(step_jobs(run), &(&1.id == first.id))
    assert :ok = StepScheduler.perform(%Oban.Job{args: %{}})
    assert [second] = step_jobs(run)
    assert second.id != first.id

    # The second takes the step.
    assert %{failure: 0} = Oban.drain_queue(queue: :agent_runs)
    assert ran(run) == %{first.id => "executing", second.id => "completed"}
    taken = run(run)
    assert %{status: :waiting, blocked_on: :tools, lease_epoch: 1} = taken

    # The first goes on, and ends having done nothing.
    :ok = Gate.release()
    assert %{failure: 0} = Task.await(slow)
    await_job(first.id, :success)
    assert ran(run) == %{first.id => "completed", second.id => "completed"}

    assert run(run) |> Map.take([:status, :lease_epoch, :step_seq, :version_number]) ==
             Map.take(taken, [:status, :lease_epoch, :step_seq, :version_number])

    assert model_calls(run) == [{"run:#{run.id}:1", :ok}]
    assert [%{status: :ready}] = invocations(run)
  end

  # Every `:step` job of `run`, in any state, by id: what a drain did for this run. A drain
  # runs every job available in the queue, and at each minute Oban's cron adds `Run`'s three
  # sweeps there (the tier empties the application's crontab, not AshOban's), so its count
  # is not this run's whenever a minute turns during the test.
  defp ran(run) do
    worker = inspect(StepWorker)

    Repo.all(
      from(j in Oban.Job,
        where: j.worker == ^worker and fragment("?->'primary_key'->>'id' = ?", j.args, ^run.id),
        select: {j.id, j.state}
      )
    )
    |> Map.new()
  end
end
