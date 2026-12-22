defmodule AshEnterprise.Induction.SleepWorkerTest do
  @moduledoc """
  The sleep pass (the synthesis plan's S3, second half): one scheduled
  consolidation that mines the hit ledger, files ADR 0079 proposals and
  nothing more. The pass bar: a planted detector is filed with its held-out
  measure; the same date re-runs without filing twice; a detector a person
  rejected is never re-filed (the rejection memory).
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Induction.{LawOutcomes, SleepWorker}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.LawProposal

  require Ash.Query
  alias AshJudgments.Calibration.Splits

  @law "01"
  @date "2026-12-12"

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  test "files a planted detector with its held-out measure, then stays idempotent", %{
    tenant: tenant
  } do
    {hit_file, miss_file} = opposite_files()
    seed_corpus(hit_file, miss_file, tenant)

    assert :ok =
             SleepWorker.perform(%Oban.Job{args: %{"date" => @date, "tenant" => tenant}})

    proposals =
      LawProposal
      |> Ash.Query.filter(law_id == ^@law)
      |> Ash.read!(tenant: tenant, authorize?: false)

    assert [proposal] = proposals
    assert proposal.status == :proposed
    assert proposal.held_out["precision"] != nil
    assert proposal.held_out["n"] > 0
    assert proposal.proposer =~ "sleep"
    assert proposal.detector["pattern"] =~ ~r/TODO/s

    # The same date derives the same seed: the walk is already completed,
    # the digest is already filed — the pass re-runs clean and files nothing.
    assert :ok =
             SleepWorker.perform(%Oban.Job{args: %{"date" => @date, "tenant" => tenant}})

    assert LawProposal
           |> Ash.Query.filter(law_id == ^@law)
           |> Ash.read!(tenant: tenant, authorize?: false)
           |> length() == 1
  end

  test "a detector a person rejected is never re-filed", %{admin: admin, tenant: tenant} do
    {hit_file, miss_file} = opposite_files()
    seed_corpus(hit_file, miss_file, tenant)

    assert :ok =
             SleepWorker.perform(%Oban.Job{args: %{"date" => @date, "tenant" => tenant}})

    # Every hit line carries the same text, so every seed's winner lands on
    # the same canonical key — the person's rejection is the key's rejection.
    [proposal] =
      LawProposal
      |> Ash.Query.filter(law_id == ^@law)
      |> Ash.read!(tenant: tenant, authorize?: false)

    assert {:ok, _rejected} =
             Ash.Changeset.for_update(proposal, :reject, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert :ok =
             SleepWorker.perform(%Oban.Job{args: %{"date" => "2026-12-13", "tenant" => tenant}})

    assert LawProposal
           |> Ash.Query.filter(law_id == ^@law)
           |> Ash.read!(tenant: tenant, authorize?: false)
           |> Enum.count(&(&1.status == :proposed)) == 0
  end

  # -- fixtures --

  defp seed_corpus(hit_file, miss_file, tenant) do
    # One single-token hit text everywhere: every proposer move collapses
    # to the same literal candidate under any seed, which pins the
    # rejection-memory test to one digest.
    hits = for file <- [hit_file, miss_file], do: {file, "TODO", :hit}
    misses = [{hit_file, "# TODO: later", :miss}]

    Enum.each(hits ++ misses, fn {file, text, outcome} ->
      LawOutcomes.record_outcome!(@law, file, text, outcome, tenant: tenant)
    end)
  end

  # The Gate 0 split is deterministic, so the fixture picks two file names
  # that sit on opposite sides: the hits must straddle both, or the pass
  # has nothing held out to earn its measure on.
  defp opposite_files do
    first =
      Enum.find(1..50, fn n -> split_of("sleep-fixture-#{n}") == :optimise end) ||
        raise "no optimise-side file"

    side = split_of("sleep-fixture-#{first}")

    other =
      Enum.find(1..50, fn n ->
        file = "sleep-fixture-#{n}"
        file != "sleep-fixture-#{first}" and split_of(file) != side
      end) || raise "no calibration-side file"

    {"sleep-fixture-#{first}", "sleep-fixture-#{other}"}
  end

  defp split_of(file) do
    Splits.assign_split(file,
      salt: "law_outcomes",
      weights: [optimise: 60, calibration: 40, test: 0]
    )
  end
end
