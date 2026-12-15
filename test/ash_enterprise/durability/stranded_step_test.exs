defmodule AshEnterprise.Durability.StrandedStepTest do
  @moduledoc """
  A process step whose job is gone, and the engine's recovery sweep
  (`AshBpmn.Runtime.SweepWorker`), which the crontab runs every five minutes.

  A step is carried by one Oban job. A worker that dies inside the step does not strand it:
  each retry takes the claim back, and after five claims the engine fails the instance. A
  claim the database refuses fails its job, and the next attempt makes it. What strands a step
  is a job that ends without having moved it: spent before the step was ever claimed, or
  cancelled. The token is then `:active`, or `:executing` under a claim nobody holds, the
  instance `:running`, and nothing is left to carry it. The sweep hands it on.

  It runs beside every healthy process there is, so most of this file is what it must not
  touch: a step that still has its job, however long it has stood, and a parked wait.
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
  # `:execution` runs all the while, so its worker races each check for the check's invocation
  # (`AshEnterprise.Process.ServiceInvocation`, "When another worker runs it").
  setup do
    Application.put_env(:ash_bpmn, :oban_testing, nil)
    Oban.pause_queue(queue: :bpmn)
    Oban.cancel_all_jobs(from(j in Oban.Job, where: j.queue == "bpmn"))

    Repo.update_all(from(i in "bpmn_instances", where: i.status == "running"),
      set: [status: "cancelled"]
    )

    on_exit(fn ->
      Application.put_env(:ash_bpmn, :oban_testing, :inline)
      Oban.resume_queue(queue: :bpmn)
    end)

    subscribe_jobs()
    %{run: started!(@person)}
  end

  describe "a step nothing carries" do
    test "killed inside the step every time: the engine gives up, and the instance fails", %{
      run: run
    } do
      [start] = live_jobs(run)
      Faults.arm(:process_invocation_settled, :kill, times: :infinity, for: run.instance.id)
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

      # Not at once: a step just made active may have its job still on the way.
      sweep!()
      assert {reports(run), live_jobs(run)} == {[], []}

      stands_for_an_hour!(run)
      for _tick <- 1..3, do: sweep!()

      assert [%{data: %{"problem" => "lost_job"}, node_id: "Start"}] = reports(run)
      settle!(run)
      assert tokens(run, "Wait") == [{:waiting, 1}]
    end

    test "its claim refused by the database, once: its own job carries it on", %{run: run} do
      [job] = live_jobs(run)

      # The claim's update waits for this row, and is cancelled there.
      holding(fn -> lock_tokens!(run) end, fn ->
        Oban.resume_queue(queue: :bpmn)
        cancel_waiting_claim()
        await_job(job.id, :failure)
      end)

      assert tokens(run, "Start") == [{:active, 0}]
      assert job!(job.id).state == "retryable"

      Oban.retry_job(job.id)
      await_job(job.id, :success)
      settle!(run)
      assert tokens(run, "Start") == [{:consumed, 1}]
      assert tokens(run, "Wait") == [{:waiting, 1}]
      assert reports(run) == []
    end
  end

  describe "what the sweep leaves alone" do
    test "a step whose job is still queued", %{run: run} do
      assert [%{state: "available"}] = live_jobs(run)
      assert_left_alone(run)
    end

    test "a step waiting for its retry, whose attempts are still its own", %{run: run} do
      job = at_the_check!(run, :raise)
      assert %{state: "retryable", attempt: 1} = job!(job.id)
      assert_left_alone(run)

      Oban.retry_job(job.id)
      await_job(job.id, :success)
      settle!(run)
      assert tokens(run, "Check") == [{:consumed, 2}]
    end

    test "a step whose job waits for a dead worker's claim to lapse", %{run: run} do
      job = at_the_check!(run, :kill)
      Oban.retry_job(job.id)
      await_job(job.id, :snoozed)
      assert %{state: "scheduled"} = job!(job.id)
      assert_left_alone(run)
      assert tokens(run, "Check") == [{:executing, 1}]
    end

    test "a step that is running, for longer than a claim lasts", %{run: run} do
      job = at_the_check_by_hand!(run)

      # The worker has claimed the step, and waits for the tenant's audit lock inside it.
      holding(fn -> Triggers.SweepWorker.lock_tenant(Repo, run.clinic.tenant) end, fn ->
        Oban.resume_queue(queue: :bpmn)
        await_advisory_waiters(1)
        assert %{state: "executing"} = job!(job.id)
        assert tokens(run, "Check") == [{:executing, 1}]
        assert_left_alone(run)
      end)

      assert await_job(job.id, :success).result == {:ok, :advanced}
      settle!(run)
      assert tokens(run, "Check") == [{:consumed, 1}]
      assert [%{status: :succeeded, lease_epoch: 1}] = invocations(run.clinic)
    end

    test "every step of many processes, with both sweeps running all the while", %{run: run} do
      runs = [run | for(_ <- 1..7, do: started!(@person))]
      test = self()

      sweeps =
        Task.async(fn ->
          Stream.repeatedly(fn ->
            for run <- runs, do: stands_for_an_hour!(run)
            sweep!()

            for run <- runs do
              args = %{"tenant" => run.clinic.tenant}
              assert :ok = Triggers.SweepWorker.perform(%Oban.Job{args: args})
            end

            send(test, :swept)

            receive do
              :stop -> :stop
            after
              0 -> :go_on
            end
          end)
          |> Enum.find_index(&(&1 == :stop))
        end)

      assert_receive :swept, 20_000
      Oban.resume_queue(queue: :bpmn)
      for run <- runs, do: settle!(run)
      send(sweeps.pid, :stop)
      assert Task.await(sweeps, 20_000) > 0

      for run <- runs do
        assert reports(run) == []
        assert Enum.map(jobs(run), &{&1.state, &1.attempt}) == List.duplicate({"completed", 1}, 3)
        for node <- ~w(Start Check), do: assert(tokens(run, node) == [{:consumed, 1}])
        assert tokens(run, "Wait") == [{:waiting, 1}]
      end
    end

    test "a step that is only slow moves once, though its job was cancelled", %{run: run} do
      job = at_the_check_by_hand!(run)
      Oban.cancel_job(job.id)

      # The worker has claimed the step and is inside the check when its claim lapses. Nothing
      # says it is still there, so the sweep takes the claim back, and the worker finishes the
      # check after it.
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
        assert_left_alone(run)
        assert tokens(run, "Wait") == [{:waiting, 1}]
      end
    end
  end

  test "each recovery is written in its own instance's tenant", %{run: run} do
    runs = [run, started!(@person)]

    for run <- runs do
      for job <- live_jobs(run), do: Oban.cancel_job(job.id)
      stands_for_an_hour!(run)
    end

    sweep!()

    for %{clinic: %{tenant: tenant}} = run <- runs do
      assert [%{organization_id: ^tenant}] = reports(run)
      assert [%{args: %{"tenant" => ^tenant}}] = live_jobs(run)
    end
  end

  describe "beside the trigger sweep, which holds the tenant's audit lock and locks the instance" do
    setup %{run: run} do
      job = at_the_check!(run, :kill)
      Oban.pause_queue(queue: :bpmn)
      Oban.cancel_job(job.id)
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

  # ── helpers ──────────────────────────────────────────────────────────────

  defp started!(wait) do
    clinic = clinic!()
    definition = publish!(clinic, process(wait))
    start!(clinic, definition)
    %{clinic: clinic, definition: definition, instance: instance!(clinic, definition)}
  end

  defp sweep!, do: assert({:ok, :swept} = SweepWorker.perform(%Oban.Job{args: %{}}))

  # Old enough to be looked at, and swept as often as a quarter of an hour would.
  defp assert_left_alone(run) do
    stands_for_an_hour!(run)
    before = {token_rows(run), jobs(run)}
    for _tick <- 1..3, do: sweep!()
    assert {reports(run), {token_rows(run), jobs(run)}} == {[], before}
  end

  # The run's check, once its first attempt has ended in `fault`; returns its job. The fault
  # is armed for this run only: a job an earlier test left behind may reach the point first.
  defp at_the_check!(run, fault) do
    [start] = live_jobs(run)
    Faults.arm(:process_invocation_settled, fault, for: run.instance.id)
    Oban.resume_queue(queue: :bpmn)
    await_job(start.id, :success)
    [job] = live_jobs(run)
    await_job(job.id, :failure)
    job
  end

  # The run's check with its job queued, the start having been run here.
  defp at_the_check_by_hand!(run) do
    [start] = live_jobs(run)
    assert {:ok, :advanced} = AdvanceWorker.perform(start)
    Oban.cancel_job(start.id)
    [job] = live_jobs(run)
    job
  end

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

  defp kill_on_start(%{id: id}) do
    handler = {__MODULE__, :kill, id}

    :telemetry.attach(handler, [:oban, :job, :start], &__MODULE__.kill_job/4, id)
    on_exit(fn -> :telemetry.detach(handler) end)
  end

  @doc false
  def kill_job(_event, _measurements, %{job: %{id: id}}, id), do: Process.exit(self(), :kill)
  def kill_job(_event, _measurements, _meta, _id), do: :ok

  defp claim_lapses!(run),
    do: backdate!(run, ["executing"], AshBpmn.Config.claim_timeout() + 60)

  defp stands_for_an_hour!(run), do: backdate!(run, ["active", "executing"], 3_600)

  # When the token entered its status, which is what the sweep goes by.
  defp backdate!(run, statuses, seconds) do
    Repo.update_all(
      from(t in "bpmn_tokens",
        where: t.instance_id == type(^run.instance.id, Ecto.UUID) and t.status in ^statuses
      ),
      set: [updated_at: DateTime.add(DateTime.utc_now(), -seconds, :second)]
    )
  end

  defp token_rows(run) do
    Repo.all(
      from(t in "bpmn_tokens",
        where: t.instance_id == type(^run.instance.id, Ecto.UUID),
        order_by: t.id,
        select: {t.id, t.status, t.attempts, t.updated_at}
      )
    )
  end

  defp parked_long_ago!(run) do
    Repo.update_all(
      from(t in "bpmn_tokens", where: t.instance_id == type(^run.instance.id, Ecto.UUID)),
      set: [parked_at: DateTime.add(DateTime.utc_now(), -3, :day)]
    )
  end

  # The run's token rows, for `holding/2`.
  defp lock_tokens!(run) do
    rows =
      from(t in "bpmn_tokens",
        where: t.instance_id == type(^run.instance.id, Ecto.UUID),
        select: t.status,
        lock: "FOR UPDATE"
      )

    ["active"] = Repo.all(rows)
  end

  # Holds what `take` locks, on a connection of its own, while `fun` runs.
  defp holding(take, fun) do
    test = self()

    holder =
      Task.async(fn ->
        Repo.transaction(fn ->
          take.()
          send(test, :holding)

          receive do
            :release -> :ok
          end
        end)
      end)

    assert_receive :holding, 10_000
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
