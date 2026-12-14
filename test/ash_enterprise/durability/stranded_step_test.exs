defmodule AshEnterprise.Durability.StrandedStepTest do
  @moduledoc """
  A process step whose job is gone, and the engine's recovery sweep
  (`AshBpmn.Runtime.SweepWorker`), which this application does not schedule.

  A step is carried by one Oban job. A worker that dies inside the step does not strand it:
  each retry takes the claim back, and after five claims the engine fails the instance. Two
  other ends do. The job is spent before the step was ever claimed, or the claim's own write
  fails and the engine reads that as another worker's win. Either way the token is `:active`,
  the instance `:running`, and nothing is left to carry it.

  The sweep recovers both, and leaves a slow step and a parked wait alone. It is not on the
  crontab because it does not ask whether an `:active` token still has its job: the last two
  tests show what that does to a step that is only queued or waiting to retry. When a bump of
  `ash_bpmn` turns them red, look again at scheduling it, and at what one sweep costs.
  """

  use AshEnterprise.DurabilityCase, async: false

  import Ecto.Query, only: [from: 2]
  import AshEnterprise.Test.Process.EvidenceChecks

  alias AshBpmn.Runtime.{AdvanceWorker, SweepWorker}
  alias AshBpmn.Triggers
  alias AshEnterprise.Bpmn.ProcessEvent
  alias AshEnterprise.Platform.SystemActor

  require Ash.Query

  @person """
  <bpmn2:userTask id="Wait" name="Review">
    <bpmn2:extensionElements>
      <ash:taskConfig>
        <ash:candidates><ash:candidate kind="role" of="Administrator"/></ash:candidates>
        <ash:outcomes><ash:outcome name="done"/></ash:outcomes>
      </ash:taskConfig>
    </bpmn2:extensionElements>
    <bpmn2:incoming>F2</bpmn2:incoming>
    <bpmn2:outgoing>F3</bpmn2:outgoing>
  </bpmn2:userTask>
  """

  @message """
  <bpmn2:receiveTask id="Wait" name="Wait for word">
    <bpmn2:extensionElements>
      <ash:subscribe resource="AshEnterprise.Execution.RunFinished" action="emit"
                     correlate="subject.id" match="data.subject"/>
    </bpmn2:extensionElements>
    <bpmn2:incoming>F2</bpmn2:incoming>
    <bpmn2:outgoing>F3</bpmn2:outgoing>
  </bpmn2:receiveTask>
  """

  @timer """
  <bpmn2:intermediateCatchEvent id="Wait" name="Two weeks">
    <bpmn2:incoming>F2</bpmn2:incoming>
    <bpmn2:outgoing>F3</bpmn2:outgoing>
    <bpmn2:timerEventDefinition id="Timer_wait">
      <bpmn2:timeDuration xsi:type="bpmn2:tFormalExpression">P14D</bpmn2:timeDuration>
    </bpmn2:timerEventDefinition>
  </bpmn2:intermediateCatchEvent>
  """

  # One check, then a wait.
  defp process(wait) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                       id="Definitions_stranded"
                       targetNamespace="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="Process_stranded" name="Check, then wait" isExecutable="true">
        <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
        <bpmn2:serviceTask id="Check" name="Check the licence is in date">
          <bpmn2:extensionElements>
            <ash:taskConfig action="check_licence_expiry"/>
          </bpmn2:extensionElements>
          <bpmn2:incoming>F1</bpmn2:incoming>
          <bpmn2:outgoing>F2</bpmn2:outgoing>
        </bpmn2:serviceTask>
        #{wait}
        <bpmn2:endEvent id="End"><bpmn2:incoming>F3</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="Check"/>
        <bpmn2:sequenceFlow id="F2" sourceRef="Check" targetRef="Wait"/>
        <bpmn2:sequenceFlow id="F3" sourceRef="Wait" targetRef="End"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  # The engine's jobs are real ones, on its own queue, which is paused until a test runs it.
  # The sweep reads every running instance there is, so those an earlier test left are ended.
  # `:execution` stays paused: its worker can claim a check's invocation before the step does,
  # and the step then fails and waits for a retry.
  setup do
    Application.put_env(:ash_bpmn, :oban_testing, nil)
    for queue <- [:bpmn, :execution], do: Oban.pause_queue(queue: queue)
    Oban.cancel_all_jobs(from(j in Oban.Job, where: j.queue == "bpmn"))

    Repo.update_all(from(i in "bpmn_instances", where: i.status == "running"),
      set: [status: "cancelled"]
    )

    on_exit(fn ->
      Application.put_env(:ash_bpmn, :oban_testing, :inline)
      for queue <- [:bpmn, :execution], do: Oban.resume_queue(queue: queue)
    end)

    subscribe_jobs()
    %{run: started!(@person)}
  end

  describe "a step nothing carries" do
    test "killed inside the step every time: the engine gives up, and the instance fails", %{
      run: run
    } do
      [start] = live_jobs(run)
      Faults.arm(:process_invocation_settled, :kill, times: :infinity)
      Oban.resume_queue(queue: :bpmn)
      await_job(start.id, :success)
      [job] = live_jobs(run)

      for attempt <- 1..5 do
        assert await_job(job.id, :failure).kind == :exit
        assert tokens(run, "Check") == [{:executing, attempt}]
        claim_lapses!(run)
        Oban.retry_job(job.id)
      end

      await_job(job.id, :success)
      assert tokens(run, "Check") == [{:dead, 6}]
      assert status(run) == :failed
    end

    test "killed before the step is claimed, until the job is spent: the sweep carries it on", %{
      run: run
    } do
      [job] = live_jobs(run)
      kill_on_start(job)
      Oban.resume_queue(queue: :bpmn)

      for _attempt <- 1..9 do
        await_job(job.id, :failure)
        Oban.retry_job(job.id)
      end

      await_job(job.id, :discard)

      assert stranded?(run, "Start")
      sweep!()
      assert [%{data: %{}, node_id: "Start"}] = reports(run)
      settle!(run)
      assert tokens(run, "Wait") == [{:waiting, 1}]
    end

    test "its claim refused by the database, once: the sweep carries it on", %{run: run} do
      [job] = live_jobs(run)

      # The claim's update waits for this row, and is cancelled there.
      holding_tokens(run, fn ->
        Oban.resume_queue(queue: :bpmn)
        cancel_waiting_claim()
        assert await_job(job.id, :success).result == {:ok, :lost_race}
      end)

      assert job!(job.id).attempt == 1
      assert stranded?(run, "Start")
      sweep!()
      settle!(run)
      assert tokens(run, "Wait") == [{:waiting, 1}]
    end
  end

  describe "what the sweep leaves alone" do
    test "a step that is only slow moves once", %{run: run} do
      [start] = live_jobs(run)
      assert {:ok, :advanced} = AdvanceWorker.perform(start)
      Oban.cancel_job(start.id)
      [job] = live_jobs(run)

      # The worker has claimed the step and is inside the check when its claim lapses. The
      # sweep takes the claim back, and the worker finishes the check after it.
      {slow, _swept} =
        in_turn(run.clinic.tenant, fn -> AdvanceWorker.perform(job) end, fn ->
          claim_lapses!(run)
          sweep!()
        end)

      assert slow == {:ok, :claim_lost}
      assert [%{data: %{"problem" => "stale_claim", "attempts" => 1}}] = reports(run)

      Oban.resume_queue(queue: :bpmn)
      settle!(run)
      assert tokens(run, "Wait") == [{:waiting, 1}]
      assert [%{status: :succeeded}] = invocations(run.clinic)
    end

    for {name, wait} <- [person: @person, message: @message, timer: @timer] do
      test "a wait for a #{name} stays parked" do
        run = started!(unquote(wait))
        Oban.resume_queue(queue: :bpmn)
        settle!(run)
        assert tokens(run, "Wait") == [{:waiting, 1}]
        parked_long_ago!(run)
        before = jobs(run)

        sweep!()

        assert tokens(run, "Wait") == [{:waiting, 1}]
        assert {reports(run), jobs(run)} == {[], before}
      end
    end
  end

  test "each recovery is written in its own instance's tenant", %{run: run} do
    runs = [run, started!(@person)]
    for run <- runs, job <- live_jobs(run), do: Oban.cancel_job(job.id)

    sweep!()

    for %{clinic: %{tenant: tenant}} = run <- runs do
      assert [%{organization_id: ^tenant}] = reports(run)
      assert [%{args: %{"tenant" => ^tenant}}] = live_jobs(run)
    end
  end

  describe "beside the trigger sweep, which holds the tenant's audit lock and locks the instance" do
    setup %{run: run} do
      [start] = live_jobs(run)
      Faults.arm(:process_invocation_settled, :kill)
      Oban.resume_queue(queue: :bpmn)
      await_job(start.id, :success)
      [job] = live_jobs(run)
      await_job(job.id, :failure)
      Oban.pause_queue(queue: :bpmn)
      claim_lapses!(run)

      # What an event that ends the instance does in that sweep's transaction.
      trigger = fn ->
        Repo.transaction(fn ->
          :ok = Triggers.SweepWorker.lock_tenant(Repo, run.clinic.tenant)
          {:ok, _} = AshBpmn.cancel_instance(run.instance, actor: SystemActor.process())
        end)
      end

      %{trigger: trigger}
    end

    test "the trigger sweep first", %{run: run, trigger: trigger} do
      assert {{:ok, _}, {:ok, :swept}} = in_turn(run.clinic.tenant, trigger, &sweep!/0)
      assert {status(run), reports(run)} == {:cancelled, []}
    end

    test "the recovery sweep first", %{run: run, trigger: trigger} do
      assert {{:ok, :swept}, {:ok, _}} = in_turn(run.clinic.tenant, &sweep!/0, trigger)
      assert {status(run), length(reports(run))} == {:cancelled, 1}
    end
  end

  describe "why the sweep is not scheduled: it reports as recovered, and runs again," do
    test "a step whose job is still queued", %{run: run} do
      assert [_queued] = live_jobs(run)
      for _tick <- 1..3, do: sweep!()
      assert {length(reports(run)), length(live_jobs(run))} == {3, 4}
    end

    test "a step waiting for its retry, whose attempts it then spends early", %{run: run} do
      [start] = live_jobs(run)
      Faults.arm(:process_invocation_settled, :raise, times: :infinity)
      Oban.resume_queue(queue: :bpmn)
      await_job(start.id, :success)
      [job] = live_jobs(run)
      await_job(job.id, :failure)
      assert %{state: "retryable", attempt: 1} = job!(job.id)

      for _tick <- 1..4 do
        sweep!()
        await_finished(List.last(jobs(run)))
      end

      # The engine's five attempts are gone before the job's own second one is due.
      assert status(run) == :failed
      assert %{state: "retryable", attempt: 1} = job!(job.id)
    end
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  defp started!(wait) do
    clinic = clinic!()
    definition = publish!(clinic, process(wait))
    start!(clinic, definition)
    %{clinic: clinic, definition: definition, instance: instance!(clinic, definition)}
  end

  defp sweep!, do: assert({:ok, :swept} = SweepWorker.perform(%Oban.Job{args: %{}}))

  defp status(run), do: instance!(run.clinic, run.definition).status

  defp tokens(run, node),
    do:
      for(token <- tokens_at(run.clinic, run.instance, node), do: {token.status, token.attempts})

  defp reports(run) do
    ProcessEvent
    |> Ash.Query.filter(instance_id == ^run.instance.id and kind == :sweep_recovered)
    |> Ash.read!(authorize?: false, tenant: run.clinic.tenant)
  end

  defp stranded?(run, node),
    do: {tokens(run, node), status(run), live_jobs(run)} == {[{:active, 0}], :running, []}

  defp jobs(run) do
    Repo.all(
      from(j in Oban.Job,
        where:
          j.worker == "AshBpmn.Runtime.AdvanceWorker" and
            fragment("? @> ?", j.args, ^%{"instance_id" => run.instance.id}),
        order_by: j.id
      )
    )
  end

  defp live_jobs(run),
    do: Enum.filter(jobs(run), &(&1.state in ~w(scheduled available executing retryable)))

  # Waits for every job of the run, those its steps enqueue included.
  defp settle!(run) do
    case live_jobs(run) do
      [] ->
        :ok

      [job | _] ->
        await_job(job.id, :success)
        settle!(run)
    end
  end

  defp await_finished(%{id: id}), do: assert_receive({:oban_job, ^id, _state, _meta}, 10_000)

  defp kill_on_start(%{id: id}) do
    handler = {__MODULE__, :kill, id}

    :telemetry.attach(handler, [:oban, :job, :start], &__MODULE__.kill_job/4, id)
    on_exit(fn -> :telemetry.detach(handler) end)
  end

  @doc false
  def kill_job(_event, _measurements, %{job: %{id: id}}, id), do: Process.exit(self(), :kill)
  def kill_job(_event, _measurements, _meta, _id), do: :ok

  defp claim_lapses!(run) do
    past = DateTime.add(DateTime.utc_now(), -AshBpmn.Config.claim_timeout() - 60, :second)

    Repo.update_all(
      from(t in "bpmn_tokens",
        where: t.instance_id == type(^run.instance.id, Ecto.UUID) and t.status == "executing"
      ),
      set: [updated_at: past]
    )
  end

  defp parked_long_ago!(run) do
    Repo.update_all(
      from(t in "bpmn_tokens", where: t.instance_id == type(^run.instance.id, Ecto.UUID)),
      set: [parked_at: DateTime.add(DateTime.utc_now(), -3, :day)]
    )
  end

  # Holds the run's token rows on a connection of its own while `fun` runs.
  defp holding_tokens(run, fun) do
    test = self()

    holder =
      Task.async(fn ->
        Repo.transaction(fn ->
          rows =
            from(t in "bpmn_tokens",
              where: t.instance_id == type(^run.instance.id, Ecto.UUID),
              select: t.status,
              lock: "FOR UPDATE"
            )

          ["active"] = Repo.all(rows)
          send(test, :holding_tokens)

          receive do
            :release -> :ok
          end
        end)
      end)

    assert_receive :holding_tokens, 10_000
    fun.()
    send(holder.pid, :release)
    Task.await(holder)
  end

  defp cancel_waiting_claim(attempts \\ 500) do
    %{rows: rows} =
      Repo.query!(
        "SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE datname = current_database() " <>
          "AND wait_event_type = 'Lock' AND query LIKE 'UPDATE \"bpmn_tokens\"%'"
      )

    cond do
      rows != [] ->
        :ok

      attempts == 0 ->
        flunk("no claim waited for the token")

      true ->
        # Polled because Postgres has no notification for a backend starting to wait.
        Process.sleep(20)
        cancel_waiting_claim(attempts - 1)
    end
  end
end
