defmodule AshEnterprise.Planning.RequestSolveTest do
  @moduledoc """
  A run a person asks for is solved (ADR 0062): `Run.request` writes the run and its one job
  together, and `AshEnterprise.Planning.RunWorker` takes it from there, one solve at a time. What
  it proposes waits for a person. Not async: the heavy slot, the model directory and the
  `:planning` config are node-global. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Planning.TestKit

  require Ash.Query

  alias AshEnterprise.Canonical.Task, as: OwnTask
  alias AshEnterprise.Decisions.Evaluation
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.{Candidate, CheckPipeline, Run, RunWorker}
  alias AshEnterprise.Planning.TestKit.RecordedBackend

  defmodule FailsOnce do
    @moduledoc false
    # A check pipeline that fails the first time it is asked, then is the real one.
    def process(run) do
      if Application.get_env(:ash_enterprise, :planning_test_failed) do
        CheckPipeline.process(run)
      else
        Application.put_env(:ash_enterprise, :planning_test_failed, true)
        {:error, :unavailable}
      end
    end
  end

  setup do
    planning = Application.get_env(:ash_enterprise, :planning, [])
    dir = Application.get_env(:ash_enterprise, :planning_model_dir)

    configure(backends: %{"fake" => RecordedBackend}, poll_ms: 50, lease_ms: 5_000)

    on_exit(fn ->
      Application.put_env(:ash_enterprise, :planning, planning)
      Application.put_env(:ash_enterprise, :planning_model_dir, dir)

      for key <- [:planning_test_refusal, :planning_test_pid, :planning_test_failed],
          do: Application.delete_env(:ash_enterprise, key)
    end)

    publish_requirements!()
    w = world!()
    task!(w, "write", 60)
    %{w: w, run: w.run}
  end

  defp configure(changes) do
    planning = Application.get_env(:ash_enterprise, :planning, [])
    Application.put_env(:ash_enterprise, :planning, Keyword.merge(planning, changes))
  end

  defp request!(w) do
    Planning.request_planning_run!(
      %{binding_id: w.binding.id, model_version_id: w.mv.id},
      w.aopts
    )
  end

  # Runs the job the request wrote, not one the test made.
  defp deliver(run) do
    [job] = jobs_of(run)
    perform_job(RunWorker, job.args)
  end

  defp reload(run), do: Planning.get_planning_run!(run.id, authorize?: false, load: [:standing])

  defp candidates(run),
    do: Ash.read!(Ash.Query.filter(Candidate, run_id == ^run.id), authorize?: false)

  defp evaluations, do: Ash.count!(Evaluation, authorize?: false)

  defp tasks(w) do
    OwnTask |> Ash.read!(w.aopts) |> Enum.map(&{&1.id, &1.version_number, &1.scheduled_start_at})
  end

  defp watch_solves, do: Application.put_env(:ash_enterprise, :planning_test_pid, self())

  test "asking writes the run's one job, which holds its id and nothing else", %{run: run} do
    assert [job] = jobs_of(run)
    assert job.args == %{"run_id" => run.id}
    assert job.queue == "planning"
    assert reload(run).standing == :waiting

    assert {:ok, %{conflict?: true}} = RunWorker.enqueue(run.id)
    assert [_one] = jobs_of(run)
  end

  test "the run and its job are written together or not at all", %{w: w} do
    before = {Ash.count!(Run, authorize?: false), length(all_enqueued(worker: RunWorker))}

    assert {:error, :undone} =
             AshEnterprise.Repo.transaction(fn ->
               assert [_job] = w |> request!() |> jobs_of()
               AshEnterprise.Repo.rollback(:undone)
             end)

    assert before == {Ash.count!(Run, authorize?: false), length(all_enqueued(worker: RunWorker))}
  end

  test "a request that is refused writes no job", %{w: w} do
    jobs = length(all_enqueued(worker: RunWorker))

    assert {:error, %Ash.Error.Invalid{}} =
             Planning.request_planning_run(
               %{binding_id: w.binding.id, model_version_id: Ash.UUID.generate()},
               w.aopts
             )

    assert length(all_enqueued(worker: RunWorker)) == jobs
  end

  test "its job solves and checks it live, and what it proposes waits for a person", ctx do
    before = tasks(ctx.w)
    evaluated = evaluations()

    assert :ok = deliver(ctx.run)

    assert %{world: :operational, scenario_ref: nil, standing: :solved} = reload(ctx.run)
    assert [%{disposition: :proposed, check_status: :correct}] = candidates(ctx.run)
    # The week's requirements, once per weekday: live decisions, recorded as such.
    assert evaluations() == evaluated + 7
    assert tasks(ctx.w) == before
  end

  test "a job delivered again after the end repeats nothing", ctx do
    assert :ok = deliver(ctx.run)
    solved = reload(ctx.run)
    evaluated = evaluations()

    Application.put_env(:ash_enterprise, :planning_test_refusal, :solver_unavailable)
    assert :ok = deliver(ctx.run)

    assert reload(ctx.run) == solved
    assert [_one] = candidates(ctx.run)
    assert evaluations() == evaluated
  end

  test "a job delivered twice at once waits for the one solve", ctx do
    watch_solves()
    evaluated = evaluations()

    first = Task.async(fn -> deliver(ctx.run) end)
    assert_receive {:solve_started, solver}, 5_000
    second = Task.async(fn -> deliver(ctx.run) end)
    refute_receive {:solve_started, _another}, 300
    send(solver, :answer)

    # Both see the end at the same moment and one checks the answer. The other may be refused;
    # Oban then delivers it again, and it finds nothing left to do.
    assert :ok in Task.await_many([first, second])
    assert :ok = deliver(ctx.run)
    refute_received {:solve_started, _another}
    assert %{lease_epoch: 1, standing: :solved} = reload(ctx.run)
    assert [%{check_status: :correct}] = candidates(ctx.run)
    assert evaluations() == evaluated + 7
  end

  test "a second request waits for the first, and its retry goes on from where it was", ctx do
    watch_solves()
    other = request!(ctx.w)

    first = Task.async(fn -> deliver(ctx.run) end)
    assert_receive {:solve_started, solver}, 5_000

    assert {:snooze, _seconds} = deliver(other)
    assert %{standing: :waiting, preparation_status: :prepared, lease_epoch: 0} = reload(other)
    refute_received {:solve_started, _another}
    evaluated = evaluations()

    send(solver, :answer)
    assert :ok = Task.await(first)

    Application.delete_env(:ash_enterprise, :planning_test_pid)
    assert :ok = deliver(other)
    assert reload(other).standing == :solved
    assert evaluations() == evaluated
  end

  test "a retry after a failed check checks the answer there is, without a second solve", ctx do
    configure(check_pipeline: FailsOnce)

    assert {:error, message} = deliver(ctx.run)
    assert message =~ "check pipeline failed"
    assert candidates(ctx.run) == []

    Application.put_env(:ash_enterprise, :planning_test_refusal, :solver_unavailable)
    assert :ok = deliver(ctx.run)
    assert %{lease_epoch: 1, standing: :solved} = reload(ctx.run)
    assert [%{disposition: :proposed, check_status: :correct}] = candidates(ctx.run)
  end

  describe "where the solver cannot run, the run ends and says why:" do
    test "no model file", ctx do
      Application.put_env(:ash_enterprise, :planning_model_dir, nil)
      assert_not_solved(ctx.run, :model_missing)
    end

    test "no prlimit", ctx do
      configure(prlimit: "no-such-prlimit")
      assert_not_solved(ctx.run, :resource_governor_unavailable)
    end

    test "no solver", ctx do
      Application.put_env(:ash_enterprise, :planning_test_refusal, :solver_unavailable)
      assert_not_solved(ctx.run, :backend_error)
    end

    defp assert_not_solved(run, reason) do
      assert :ok = deliver(run)

      assert %{solve_status: :backend_failed, outcome_reason: ^reason, standing: :not_solved} =
               reload(run)

      assert candidates(run) == []
      # Ended: a retry does not try again.
      assert :ok = deliver(run)
      assert reload(run).outcome_reason == reason
    end
  end
end
