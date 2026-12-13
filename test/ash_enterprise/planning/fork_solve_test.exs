defmodule AshEnterprise.Planning.ForkSolveTest do
  @moduledoc """
  A copied plan is solved (ADR 0080): `Candidate.fork_world` enqueues the run it asks for, and
  `AshEnterprise.Planning.RunWorker` prepares, solves and checks it inside its scenario. The
  backend answers with a plan for the tasks it is handed and the check pipeline is the real
  one. Not async: the heavy slot, the model directory and the `:planning` config are
  node-global. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Planning.TestKit

  require Ash.Query

  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Decisions.Evaluation
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.{Candidate, CheckPipeline, CheckResult, Run, RunWorker}
  alias AshEnterprise.Planning.Registry, as: PlanningRegistry

  defmodule Backend do
    @moduledoc false
    # Schedules every task it is handed from slot 400, and says what it was asked.
    @behaviour AshPlanning.Backend

    @impl true
    def start(problem, _opts) do
      case Application.get_env(:ash_enterprise, :planning_test_refusal) do
        nil -> {:ok, {make_ref(), problem}}
        kind -> {:error, %AshPlanning.Error{kind: kind}}
      end
    end

    @impl true
    def await({_ref, problem}, _timeout) do
      %{"n_tasks" => tasks, "n_meetings" => meetings} = problem.data

      {:ok,
       %AshPlanning.SolveResult{
         status: :feasible,
         complete?: true,
         payload: %{
           candidates: [
             %{
               index: 1,
               objective: "1",
               checker_output: nil,
               checker_ok?: true,
               data: %{
                 "scheduled" => List.duplicate(true, tasks),
                 "start" => Enum.map(0..(tasks - 1)//1, &(400 + &1 * 10)),
                 "attended" => List.duplicate(true, meetings)
               }
             }
           ]
         }
       }}
    end

    @impl true
    def cancel(_ref), do: :ok

    @impl true
    def status(_ref), do: {:error, :not_running}

    @impl true
    def capabilities, do: Map.new(AshPlanning.Backend.capability_keys(), &{&1, true})
  end

  setup do
    planning = Application.get_env(:ash_enterprise, :planning, [])
    dir = Application.get_env(:ash_enterprise, :planning_model_dir)

    configure = fn changes ->
      Application.put_env(:ash_enterprise, :planning, Keyword.merge(planning, changes))
    end

    configure.(backends: %{"fake" => Backend}, poll_ms: 50, lease_ms: 5_000)

    on_exit(fn ->
      Application.put_env(:ash_enterprise, :planning, planning)
      Application.put_env(:ash_enterprise, :planning_model_dir, dir)
      Application.delete_env(:ash_enterprise, :planning_test_refusal)
    end)

    publish_requirements!()
    w = world!()
    task!(w, "write", 60)
    {run, _payload} = solved!(w)
    :ok = CheckPipeline.process(run)
    [live] = Planning.list_planning_candidates!(w.aopts)
    %{w: w, live: live, source: run}
  end

  defp fork!(ctx, from \\ nil) do
    ref =
      Candidate
      |> Ash.ActionInput.for_action(:fork_world, %{from: from}, ctx.w.aopts)
      |> Ash.run_action!()

    "plan:" <> name = ref
    Run |> Ash.Query.filter(scenario_ref == ^name) |> Ash.read_one!(ctx.w.aopts)
  end

  defp perform(run), do: perform_job(RunWorker, %{"run_id" => run.id})
  defp reload(run), do: Planning.get_planning_run!(run.id, authorize?: false, load: [:standing])

  defp of_run(run),
    do: Ash.read!(Ash.Query.filter(Candidate, run_id == ^run.id), authorize?: false)

  defp evaluations, do: Ash.count!(Evaluation, authorize?: false)

  defp live_rows(ctx) do
    tasks =
      Task
      |> Ash.Query.sort(:id)
      |> Ash.read!(ctx.w.aopts)
      |> Enum.map(&{&1.id, &1.version_number})

    runs =
      for id <- [ctx.source.id], run = reload(%{id: id}), do: {id, run.version_number}

    {tasks, runs, Ash.get!(Candidate, ctx.live.id, authorize?: false).version_number}
  end

  test "a copy enqueues its own solve, once, and says what it is a copy of", ctx do
    copy = fork!(ctx)

    assert [%{args: %{"run_id" => id} = args}] = all_enqueued(worker: RunWorker)
    assert id == copy.id
    assert args == %{"run_id" => copy.id}

    assert %{world: :scenario, forked_from_scenario_ref: nil} = copy
    assert copy.forked_from_run_id == ctx.source.id
    assert reload(copy).standing == :waiting

    again = fork!(ctx, "plan:" <> copy.scenario_ref)
    assert again.forked_from_run_id == copy.id
    assert again.forked_from_scenario_ref == copy.scenario_ref
  end

  test "the run and its job are written together or not at all", ctx do
    runs = Ash.count!(Run, authorize?: false)

    assert {:error, :undone} =
             AshEnterprise.Repo.transaction(fn ->
               fork!(ctx)
               AshEnterprise.Repo.rollback(:undone)
             end)

    assert Ash.count!(Run, authorize?: false) == runs
    assert all_enqueued(worker: RunWorker) == []
    assert Ash.Resource.Info.action(Candidate, :fork_world).transaction?
  end

  test "its job solves and checks it in the scenario, and nothing live changes", ctx do
    copy = fork!(ctx)
    before = live_rows(ctx)
    evaluated = evaluations()

    assert :ok = perform(copy)

    solved = reload(copy)
    assert %{world: :scenario, preparation_status: :prepared, standing: :solved} = solved
    assert solved.scenario_ref == copy.scenario_ref
    assert solved.snapshot_digest != ctx.source.snapshot_digest

    assert [%{disposition: :proposed, check_status: :correct} = candidate] = of_run(copy)

    assert [check] =
             Ash.read!(Ash.Query.filter(CheckResult, candidate_id == ^candidate.id),
               authorize?: false
             )

    for {resource, record} <- [{Run, solved}, {Candidate, candidate}, {CheckResult, check}] do
      assert [%{metadata: %{"execution_context" => "scenario"}} | _] = events(resource, record.id)
    end

    # What it read is the asker's own, as they are now: the same task.
    {:ok, payload} = AshEnterprise.Planning.SnapshotBuilder.problem_payload(solved)
    assert [_only] = payload["ids"]["tasks"]

    assert live_rows(ctx) == before
    assert evaluations() == evaluated
    assert {:error, _} = Planning.apply_planning_candidate(candidate, ctx.w.aopts)
  end

  test "an operational run still records what its decision answered", ctx do
    evaluated = evaluations()

    run =
      Planning.request_planning_run!(
        %{binding_id: ctx.w.binding.id, model_version_id: ctx.w.mv.id},
        ctx.w.aopts
      )

    assert :ok = perform(run)
    assert evaluations() == evaluated + 7
    assert reload(run).forked_from_run_id == nil
  end

  test "a second copy waits while a solve has the one slot", ctx do
    copy = fork!(ctx)
    parent = self()

    holder =
      start_supervised!(
        {Elixir.Task,
         fn ->
           {:ok, _} = PlanningRegistry.claim_heavy_slot(Ecto.UUID.generate(), 1)
           send(parent, :held)
           receive do: (:release -> :ok)
         end}
      )

    assert_receive :held
    assert {:snooze, _} = perform(copy)
    assert reload(copy).standing == :waiting
    send(holder, :release)
  end

  describe "where the solver cannot run" do
    test "no model files: the run ends, and says it is the model", ctx do
      copy = fork!(ctx)
      Application.put_env(:ash_enterprise, :planning_model_dir, nil)
      assert :ok = perform(copy)

      assert %{solve_status: :backend_failed, outcome_reason: :model_missing} = run = reload(copy)
      assert run.standing == :not_solved
      assert of_run(copy) == []
    end

    test "no prlimit: the run ends, and says it is the limits", ctx do
      planning = Application.get_env(:ash_enterprise, :planning, [])

      Application.put_env(
        :ash_enterprise,
        :planning,
        Keyword.put(planning, :prlimit, "no-such-prlimit")
      )

      copy = fork!(ctx)
      assert :ok = perform(copy)

      assert %{solve_status: :backend_failed, outcome_reason: :resource_governor_unavailable} =
               run = reload(copy)

      assert run.standing == :not_solved
    end

    test "no solver: the run ends as a failed backend", ctx do
      Application.put_env(:ash_enterprise, :planning_test_refusal, :solver_unavailable)
      copy = fork!(ctx)
      assert :ok = perform(copy)

      assert %{solve_status: :backend_failed, outcome_reason: :backend_error} =
               run = reload(copy)

      assert run.standing == :not_solved
    end
  end

  test "a missing estimate stops the copy before a solve", ctx do
    copy = fork!(ctx)
    task!(ctx.w, "no estimate")
    assert :ok = perform(copy)
    assert %{preparation_status: :needs_input, standing: :needs_input} = reload(copy)
  end

  defp events(resource, id) do
    AshEnterprise.Audit.EventLog
    |> Ash.Query.filter(resource == ^resource and record_id == ^id)
    |> Ash.read!(authorize?: false)
  end
end
