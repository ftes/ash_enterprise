defmodule AshEnterprise.Planning.CheckPipelineTest do
  @moduledoc """
  The pipeline proposes a candidate per solver solution, records the MiniZinc checker's
  verdict and the independent validator's separately, and is idempotent.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Planning.TestKit

  import AshEnterprise.Test.LineageFixtures, only: [inline_store!: 0]

  alias AshEnterprise.Lineage
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.CheckPipeline

  setup do
    publish_requirements!()
    w = world!()
    task!(w, "write", 60)
    task!(w, "review", 30)
    %{w: w}
  end

  defp candidates(run, w),
    do:
      Planning.list_planning_candidates!(
        Keyword.put(w.aopts, :query, filter: [run_id: run.id], sort: [index: :asc])
      )

  test "a correct candidate is proposed, checked twice and recorded correct", %{w: w} do
    {run, _payload} = solved!(w)
    assert :ok = CheckPipeline.process(run)

    assert [candidate] = candidates(run, w)
    assert candidate.index == 0
    assert candidate.check_status == :correct
    assert candidate.disposition == :proposed
    assert candidate.unresolved_obligations == []

    assert [result] = Planning.list_planning_check_results!(w.aopts)
    assert {result.checker_status, result.validator_status} == {:correct, :correct}
  end

  test "processing twice does not duplicate candidates or checks", %{w: w} do
    {run, _} = solved!(w)
    assert :ok = CheckPipeline.process(run)
    assert :ok = CheckPipeline.process(run)
    assert [_one] = candidates(run, w)
    assert [_one] = Planning.list_planning_check_results!(w.aopts)
  end

  test "the checker and the validator are recorded separately", %{w: w} do
    {run, _} =
      solved!(w,
        candidate: %{"checker_ok" => false, "checker_output" => "=====UNSATISFIABLE====="}
      )

    assert :ok = CheckPipeline.process(run)
    assert [%{check_status: :incorrect}] = candidates(run, w)
    assert [r] = Planning.list_planning_check_results!(w.aopts)
    assert {r.checker_status, r.validator_status} == {:incorrect, :correct}
    assert r.checker_output_digest =~ ~r/\A[0-9a-f]{64}\z/
  end

  test "the validator can reject a candidate the checker passed", %{w: w} do
    bad = %{"scheduled" => [true, true], "start" => [-1, -1], "attended" => []}
    {run, _} = solved!(w, candidate: %{"data" => bad})
    assert :ok = CheckPipeline.process(run)
    assert [r] = Planning.list_planning_check_results!(w.aopts)
    assert {r.checker_status, r.validator_status} == {:correct, :incorrect}
    assert r.validator_reason == "negative_start"
  end

  test "a scenario run's check lineage is stored as scenario and never posted", %{w: w} do
    inline_store!()
    test_pid = self()
    previous_url = Application.get_env(:ash_open_lineage, :http_base_url)
    previous = Application.get_env(:ash_enterprise, AshEnterprise.Lineage.Transport)

    Application.put_env(:ash_open_lineage, :http_base_url, "https://marquez.example.test")

    Application.put_env(:ash_enterprise, AshEnterprise.Lineage.Transport,
      poster: fn event ->
        send(test_pid, {:posted, event})
        :ok
      end
    )

    on_exit(fn ->
      if previous_url,
        do: Application.put_env(:ash_open_lineage, :http_base_url, previous_url),
        else: Application.delete_env(:ash_open_lineage, :http_base_url)

      if previous,
        do: Application.put_env(:ash_enterprise, AshEnterprise.Lineage.Transport, previous),
        else: Application.delete_env(:ash_enterprise, AshEnterprise.Lineage.Transport)
    end)

    scenario =
      Planning.request_planning_run!(
        %{
          binding_id: w.binding.id,
          model_version_id: w.mv.id,
          world: :scenario,
          scenario_ref: "what-if-1"
        },
        w.aopts ++ [authorize?: true]
      )

    {solved, _payload} = solved!(%{w | run: scenario})
    assert :ok = CheckPipeline.process(solved)

    run = Ash.get!(Lineage.Run, scenario.id, authorize?: false, tenant: w.admin.tenant)
    assert run.execution_context == :scenario

    refute_received {:posted, %{"job" => %{"namespace" => "planning", "name" => "solve_check"}}}
  end
end
