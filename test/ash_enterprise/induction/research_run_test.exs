defmodule AshEnterprise.Induction.ResearchRunTest do
  @moduledoc """
  S4's pass bar (the synthesis plan's harness): a killed walk resumes
  through its checkpoint and reproduces the uninterrupted frontier exactly,
  on two seeds — and a resumed walk that disagreed would kill the harness.
  Through the checkpoint resource, the facade, and the Oban worker: the
  signals fire (checkpointed on saves, completed at the end), the row
  closes with a stop reason and a frontier digest, and the Oban queue runs
  a job to completion.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  require Ash.Query

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  import Ash.Signals.Test

  alias AshEnterprise.Induction.{LawOutcomes, Research, ResearchWorker}
  alias AshEnterprise.SystemOne.InductionCheckpoint

  @law "77"

  @hit_texts [
    "pid = Agent.start_link(fn -> :ok end, name: :cache_one)",
    "pid = Agent.start_link(fn -> :ok end, name: :cache_two)",
    "pid = Agent.start_link(fn -> :ok end, name: :cache_three)"
  ]

  @miss_texts [
    "# pid = Agent.start_link(fn -> :ok end, name: :cache_one)",
    "GenServer.start_link(fn -> :ok end, name: :cache_two)"
  ]

  setup :capture_signals

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()

    hit_files =
      Enum.with_index(@hit_texts, fn text, i ->
        Enum.map(0..5, fn copy -> {"lib/run_law_#{i}_#{copy}.ex", text} end)
      end)
      |> List.flatten()

    miss_files = Enum.with_index(@miss_texts, fn text, i -> {"lib/run_miss_#{i}.ex", text} end)

    for {file, text} <- hit_files do
      LawOutcomes.record_outcome!(@law, file, text, :hit, tenant: admin.tenant)
    end

    for {file, text} <- miss_files do
      LawOutcomes.record_outcome!(@law, file, text, :miss, tenant: admin.tenant)
    end

    %{admin: admin, tenant: admin.tenant}
  end

  defp opts(seed, max_generations, run_ref, tenant) do
    [
      space: "laws",
      seed: seed,
      max_generations: max_generations,
      run_ref: run_ref,
      tenant: tenant,
      cases_digest: LawOutcomes.corpus_digest(LawOutcomes.corpus(@law, tenant: tenant))
    ]
  end

  # The facade is called with the test's tenant through a tiny wrapper so
  # machinery writes land in the sandbox.
  defp research_run(seed, max_generations, run_ref, tenant) do
    cases =
      @law
      |> LawOutcomes.corpus(tenant: tenant)
      |> Enum.map(fn row ->
        %{line_text: row.line_text, outcome: row.outcome, file: row.file, law_id: row.law_id}
      end)

    context = %{law_id: @law, tier: :likely, paths: [], proposals_per_generation: 12}

    Research.run!(
      AshAgentTools.Laws.Induction.Space,
      [AshAgentTools.Laws.Induction.Proposers],
      AshAgentTools.Laws.Induction.Scorer,
      cases,
      opts(seed, max_generations, run_ref, tenant) ++ [context: context, early_stop_rounds: 25]
    )
  end

  defp frontier(result) do
    Enum.map(result.candidates, fn candidate ->
      {candidate.key, candidate.total_score, candidate.error_score}
    end)
  end

  test "a killed walk resumes through its checkpoint and reproduces the uninterrupted frontier, on two seeds",
       %{
         tenant: tenant
       } do
    for seed <- [13, 9] do
      killed_ref = "killed-#{seed}"

      {:ok, uninterrupted} = research_run(seed, 30, "uninterrupted-#{seed}", tenant)

      # The kill: the walk stops mid-way, its checkpoint saved.
      {:ok, _partial} = research_run(seed, 5, killed_ref, tenant)

      rows =
        InductionCheckpoint
        |> Ash.Query.filter(space == "laws" and run_ref == ^killed_ref)
        |> Ash.read!(tenant: tenant, authorize?: false)

      assert Enum.count(rows) == 1
      row = List.first(rows)

      assert row.status == :completed
      assert row.generation == 5
      assert row.state != nil
      assert row.seed == seed

      # The retry resumes from the saved snapshot and reproduces the
      # uninterrupted walk's frontier exactly. The completion signal fired
      # when the resumed walk closed the walk.
      {:ok, resumed} = research_run(seed, 30, killed_ref, tenant)

      assert_signal_emitted(AshEnterprise.Induction.Signals, :run_completed, %{
        space: "laws",
        run_ref: ^killed_ref
      })

      assert frontier(resumed) == frontier(uninterrupted)
      assert resumed.evaluations == uninterrupted.evaluations
      assert resumed.generations_run == uninterrupted.generations_run

      row = Ash.reload!(row, authorize?: false, tenant: tenant)
      assert row.status == :completed
      assert row.stop_reason == to_string(uninterrupted.stop_reason)
      assert row.result_digest == Research.result_digest(uninterrupted)
    end
  end

  test "a walk that reached its stop generation is not run again under the same ref", %{
    tenant: tenant
  } do
    {:ok, _} = research_run(13, 30, "once", tenant)

    row =
      InductionCheckpoint
      |> Ash.Query.filter(space == "laws" and run_ref == "once")
      |> Ash.read_one!(tenant: tenant, authorize?: false)

    assert row.status == :completed

    # Asking for a generation the walk already reached refuses: there is
    # nothing left to do. Asking for MORE resumes with the extra budget.
    assert {:error, {:walk_already_completed, "once"}} =
             research_run(13, row.generation, "once", tenant)

    assert {:ok, extended} = research_run(13, row.generation + 10, "once", tenant)
    assert extended.generations_run >= row.generation
  end

  test "the checkpoint signals fire on saves and completion", %{
    tenant: tenant
  } do
    ref = "signals-#{System.unique_integer([:positive])}"
    {:ok, _} = research_run(13, 4, ref, tenant)

    row =
      InductionCheckpoint
      |> Ash.Query.filter(space == "laws" and run_ref == ^ref)
      |> Ash.read_one!(tenant: tenant, authorize?: false)

    generation = row.generation

    assert_signal_emitted(AshEnterprise.Induction.Signals, :run_checkpointed, %{
      space: "laws",
      run_ref: ^ref,
      generation: ^generation
    })

    assert_signal_emitted(AshEnterprise.Induction.Signals, :run_completed, %{
      space: "laws",
      run_ref: ^ref
    })
  end

  test "the Oban worker runs a walk to completion and closes its checkpoint", %{tenant: tenant} do
    ref = "worker-#{System.unique_integer([:positive])}"

    args = %{
      "space" => "laws",
      "run_ref" => ref,
      "seed" => 13,
      "max_generations" => 6,
      "law_id" => @law,
      "proposals_per_generation" => 12,
      "tenant" => tenant
    }

    job =
      args
      |> ResearchWorker.new()
      |> Oban.insert!()

    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :induction)

    assert job.id != nil

    row =
      InductionCheckpoint
      |> Ash.Query.filter(space == "laws" and run_ref == ^ref)
      |> Ash.read_one!(tenant: tenant, authorize?: false)

    assert row.status == :completed
    assert row.generation >= 1
    assert row.result_digest != nil
  end

  test "an unknown space fails honestly", %{tenant: _tenant} do
    assert {:error, :unknown_space} =
             ResearchWorker.perform(%Oban.Job{
               args: %{"space" => "dreams", "run_ref" => "x", "seed" => 1, "max_generations" => 1}
             })
  end
end
