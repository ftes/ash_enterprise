defmodule AshEnterprise.Durability.RunPauseTest do
  @moduledoc """
  A paused run claims no step, against real commits and a real Oban: workers that claim while
  it is being paused, the sweeps, a retried job, a worker that died, an approval that lands
  while it is paused, and an Oban that stopped and started again.

  In each test the run's own lease epoch is the witness: it is raised by every claim and by
  nothing else, so a run whose epoch is what it was when it was paused has claimed nothing.
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.Execution.Runs
  import Ecto.Query, only: [from: 2]

  alias AshAgent.Run.Stepper
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Invocation, Run}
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

  defp as(member), do: [actor: member.actor, tenant: member.tenant]
  defp drain(queue), do: Oban.drain_queue(queue: queue, with_recursion: true)

  # When a worker moved the run between the pause's read and its write, the pause is refused
  # as stale and asked again.
  defp pause!(run, member, attempts \\ 100) do
    case Execution.pause_agent_run(run.id, as(member)) do
      {:ok, paused} -> paused
      {:error, _moved} when attempts > 1 -> pause!(run, member, attempts - 1)
    end
  end

  # A minute of the scheduler: every sweep a run and its tool calls have, then every job
  # they and earlier writes enqueued.
  defp sweep! do
    for scheduler <- [
          Run.StepScheduler,
          Run.RecoverScheduler,
          Invocation.ExecuteScheduler,
          Invocation.ApplyDecisionScheduler,
          Invocation.ReconcileScheduler
        ],
        do: Oban.insert!(scheduler.new(%{}))

    for _ <- 1..2, queue <- [:execution, :agent_runs], do: drain(queue)
    :ok
  end

  defp claimed_nothing!(paused) do
    now = run(paused)
    assert now.lease_epoch == paused.lease_epoch
    assert now.paused_at == paused.paused_at
    now
  end

  # A worker that takes one step after another until told to stop: it claims, works for a few
  # reads' time, records a step that leaves the run queued, and claims again. Returns the
  # epochs it claimed.
  defp work(run, stop, epochs \\ []) do
    if :atomics.get(stop, 1) == 1,
      do: epochs,
      else: work(run, stop, take_step(run) ++ epochs)
  end

  defp take_step(run) do
    opts = oban(run.organization_id)

    with {:ok, %{} = due} <- Stepper.due(Run, run.id, opts),
         {:ok, claimed} <- Stepper.claim(due, opts) do
      for _ <- 1..20, do: run(run)
      record!(claimed, opts)
      [claimed.lease_epoch]
    else
      _nothing_to_claim -> []
    end
  end

  # The lease stays this worker's through a pause, so its record goes in on the second try.
  defp record!(claimed, opts) do
    input = %{epoch: claimed.lease_epoch, outcome: :queued}

    case claimed |> Ash.Changeset.for_update(:record_step, input, opts) |> Ash.update() do
      {:ok, recorded} -> recorded
      {:error, _moved} -> claimed |> run() |> record!(opts)
    end
  end

  test "a claim and a pause at the same moment: the claim is before the pause, or is not", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    firsts =
      for _round <- 1..25 do
        {:ok, run} = start(nurse)
        opts = oban(run.organization_id)
        {:ok, found} = Stepper.due(Run, run.id, opts)

        [pause | claims] =
          race(4, fn
            0 -> Execution.pause_agent_run(run.id, as(admin))
            _ -> Stepper.claim(found, opts)
          end)

        claimed = Enum.count(claims, &match?({:ok, _claimed}, &1))

        case pause do
          # Paused with the epoch the run started with: every claim lost.
          {:ok, %{lease_epoch: epoch} = paused} when epoch == run.lease_epoch ->
            assert claimed == 0
            claimed_nothing!(paused)
            :pause

          # One claim was first. The pause then held that run, or was refused and is asked
          # again; either way there is no other claim.
          _after_a_claim ->
            assert claimed == 1
            paused = if match?({:ok, _}, pause), do: elem(pause, 1), else: pause!(run, admin)
            assert paused.lease_epoch == run.lease_epoch + 1
            assert {:error, _not_claimed} = Stepper.claim(run(run), opts)
            claimed_nothing!(paused)
            :claim
        end
      end

    # Which came first is the scheduler's choice; both orders are held to the same rule.
    assert Enum.all?(firsts, &(&1 in [:pause, :claim]))
  end

  test "workers claiming while the run is paused: none claims after it", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    for _round <- 1..5 do
      {:ok, run} = start(nurse)
      stop = :atomics.new(1, [])
      workers = for _ <- 1..3, do: Task.async(fn -> work(run, stop) end)

      # Claims are under way before the pause, and go on being tried after it.
      wait_until(fn -> run(run).lease_epoch >= 3 end)
      paused = pause!(run, admin)
      for _ <- 1..20, do: step!(run)
      :atomics.put(stop, 1, 1)
      epochs = workers |> Task.await_many(30_000) |> List.flatten()

      assert Enum.max(epochs) == paused.lease_epoch
      assert %{status: :queued} = claimed_nothing!(paused)
    end

    refute_received {:model_request, _messages, _tools, _opts}
  end

  # Asks again until `fun` holds; each ask is a query, so this waits on the database.
  defp wait_until(fun, left \\ 5_000)
  defp wait_until(_fun, 0), do: flunk("the workers claimed nothing")
  defp wait_until(fun, left), do: fun.() || wait_until(fun, left - 1)

  test "a worker that found the run before the pause loses to it", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    {:ok, run} = start(nurse)
    opts = oban(run.organization_id)
    {:ok, found} = Stepper.due(Run, run.id, opts)
    paused = pause!(run, admin)

    assert race(4, fn _ -> Stepper.claim(found, opts) end) ==
             List.duplicate({:error, :not_claimable}, 4)

    # And on the claim's own filter alone, with the row's lock as it now is.
    assert {:error, :not_claimable} = Stepper.claim(%{paused | paused_at: nil}, opts)
    claimed_nothing!(paused)
  end

  test "its jobs and the sweeps step nothing, and resuming it steps it once", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    script!([{:text, ~s({"recorded": 0})}])
    {:ok, run} = start(nurse)
    paused = pause!(run, admin)

    assert [_job] = step_jobs(run)
    # Nothing finds it, so the sweeps enqueue no job for it, every minute it is held.
    assert {:ok, nil} = Stepper.due(Run, run.id, oban(run.organization_id))
    sweep!()
    claimed_nothing!(paused)
    assert model_calls(run) == []
    assert step_jobs(run) == []

    assert {:ok, %{paused_at: nil}} = Execution.resume_agent_run(run.id, as(admin))
    drain(:agent_runs)
    assert %{status: :completed} = run(run)
    assert length(model_calls(run)) == 1
  end

  test "a worker that died mid-call: recovered, its job retried, and still paused", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    script!([{:exit, :killed}, {:text, ~s({"recorded": 0})}])
    {:ok, run} = start(nurse)
    assert %{failure: 1} = Oban.drain_queue(queue: :agent_runs)
    assert %{status: :running} = run(run)

    paused = pause!(run, admin)
    elapse_lease!(run)
    sweep!()
    assert %{status: :queued} = claimed_nothing!(paused)

    for job <- step_jobs(run), do: :ok = Oban.retry_job(job.id)
    drain(:agent_runs)
    claimed_nothing!(paused)
    assert length(model_calls(run)) == 1

    {:ok, _resumed} = Execution.resume_agent_run(run.id, as(admin))
    drain(:agent_runs)
    assert %{status: :completed} = run(run)
  end

  test "a step already running finishes and is recorded, and the next one waits", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    # An answer that does not fit the output, so the step leaves the run queued for a repair.
    script!([{:pause, "SYNTHETIC: thinking"}, {:text, ~s({"recorded": 0})}])
    {:ok, run} = start(nurse)
    step = Task.async(fn -> step!(run) end)
    assert_receive {:model_request, _messages, _tools, _opts}, 10_000

    paused = pause!(run, admin)
    assert paused.status == :running
    send(step.pid, :scripted_continue)
    assert Task.await(step, 30_000) == :queued

    sweep!()
    assert %{status: :queued} = claimed_nothing!(paused)
    assert [_one_call] = model_calls(run)
    assert Enum.any?(journal(run), &match?({_seq, :assistant}, &1))

    {:ok, _resumed} = Execution.resume_agent_run(run.id, as(admin))
    drain(:agent_runs)
    assert %{status: :completed} = run(run)
    assert [_first, _repair] = model_calls(run)
  end

  test "its deadline passes while it is paused: nothing happens until it is resumed", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    {:ok, run} = start(nurse)
    paused = pause!(run, admin)
    deadline_passes!(run)

    sweep!()
    assert %{status: :queued} = claimed_nothing!(paused)

    {:ok, _resumed} = Execution.resume_agent_run(run.id, as(admin))
    sweep!()
    assert %{status: :failed, failure_class: :timeout} = run(run)
    assert model_calls(run) == []
  end

  # Written past the actions, as the clock is.
  defp deadline_passes!(run) do
    past = DateTime.add(DateTime.utc_now(), -60, :second)

    {1, _} =
      AshEnterprise.Repo.update_all(
        from(r in "exec_agent_runs", where: r.id == type(^run.id, Ecto.UUID)),
        set: [deadline_at: past]
      )
  end

  test "an approval given while it is paused runs the call, and the run waits", %{
    clinic: %{admin: admin, nurse: nurse, tenant: tenant} = clinic
  } do
    published!(clinic, %{}, Intake)
    lead = DailyFixtures.member!(admin, "Clinic lead", [])
    title = "SYNTHETIC: intake note #{System.unique_integer([:positive])}"

    script!([
      {:tools,
       [{"call_note", "clinic_note_record_signed_off", %{"input" => %{"title" => title}}}]},
      {:text, ~s({"recorded": 1})}
    ])

    {:ok, run} = start(nurse, "SYNTHETIC: record the intake note.", "clinic.intake")
    drain(:agent_runs)
    assert [%{status: :awaiting_approval} = call] = invocations(run)
    paused = pause!(run, admin)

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

    sweep!()
    assert [%{status: :succeeded}] = invocations(run)
    assert %{status: :waiting} = claimed_nothing!(paused)
    assert length(model_calls(run)) == 1

    {:ok, _resumed} = Execution.resume_agent_run(run.id, as(admin))
    drain(:agent_runs)
    assert %{status: :completed} = run(run)
  end

  test "Oban stops and starts again: the pause is in the row, not in a process", %{
    clinic: %{admin: admin, nurse: nurse}
  } do
    {:ok, run} = start(nurse)
    paused = pause!(run, admin)

    supervisor = AshEnterprise.Supervisor
    {id, _pid, _type, _modules} = supervisor |> Supervisor.which_children() |> Enum.find(&oban?/1)
    :ok = Supervisor.terminate_child(supervisor, id)
    {:ok, _pid} = Supervisor.restart_child(supervisor, id)
    for queue <- [:agent_runs, :execution], do: :ok = Oban.pause_queue(queue: queue)

    sweep!()
    claimed_nothing!(paused)
    assert model_calls(run) == []
  end

  defp oban?({id, _pid, _type, _modules}), do: id == Oban
end
