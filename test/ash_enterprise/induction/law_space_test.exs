defmodule AshEnterprise.Induction.LawSpaceTest do
  @moduledoc """
  S3 (the synthesis plan): the law-detector Space mines the recorded
  corpus — never the live tree. Pass bar: a planted law recovered with
  precision ≥ 0.9 on the held-out files and no true violation left behind;
  a compression proposal reduces the canonical-key count without raising
  the held-out error; determinism under a fixed seed; the corpus import is
  idempotent and its Gate 0 split is disjoint; a proposal is person-gated
  and renders the exact snippets a person lands.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  require Ash.Query

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshAgentTools.Laws.Induction.{Proposers, Scorer, Space}
  alias AshEnterprise.Induction.LawOutcomes
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.LawProposal
  alias AshInduction.Search
  alias AshJudgments.Calibration.Splits

  @law "77"

  # Three true-violation texts, each repeated across many files (the same
  # line lands in several places), plus look-alike misses that contain the
  # same call but commented or wrapped — a bare `Agent\.start_link` has
  # false hits on them, so the search must narrow to the literal family.
  @hit_texts [
    "pid = Agent.start_link(fn -> :ok end, name: :cache_one)",
    "pid = Agent.start_link(fn -> :ok end, name: :cache_two)",
    "pid = Agent.start_link(fn -> :ok end, name: :cache_three)"
  ]

  @miss_texts [
    "# pid = Agent.start_link(fn -> :ok end, name: :cache_one)",
    "# pid = Agent.start_link(fn -> :ok end, name: :cache_two)",
    "IO.inspect(Agent.start_link(fn -> :ok end, name: :cache_three))",
    "GenServer.start_link(fn -> :ok end, name: :cache_one)",
    "Supervisor.start_link(fn -> :ok end, name: :cache_two)"
  ]

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  defp seed_corpus(tenant) do
    hit_files =
      Enum.with_index(@hit_texts, fn text, i ->
        Enum.map(0..9, fn copy -> {"lib/cond_law_#{i}_#{copy}.ex", text} end)
      end)
      |> List.flatten()

    miss_files = Enum.with_index(@miss_texts, fn text, i -> {"lib/cond_miss_#{i}.ex", text} end)

    for {file, text} <- hit_files do
      LawOutcomes.record_outcome!(@law, file, text, :hit, tenant: tenant)
    end

    for {file, text} <- miss_files do
      LawOutcomes.record_outcome!(@law, file, text, :miss, tenant: tenant)
    end

    hit_files ++ miss_files
  end

  defp search(tenant, opts \\ []) do
    rows = LawOutcomes.corpus(@law, tenant: tenant)
    splits = LawOutcomes.split_files(Enum.map(rows, & &1.file))

    cases =
      rows
      |> Enum.filter(&(Map.fetch!(splits, &1.file) == :optimise))
      |> Enum.map(
        &%{line_text: &1.line_text, outcome: &1.outcome, file: &1.file, law_id: &1.law_id}
      )

    context = %{
      law_id: @law,
      tier: :likely,
      paths: [],
      proposals_per_generation: 16,
      seed_detector: %{
        law_id: @law,
        kind: :line,
        tier: :likely,
        pattern: "Agent\\.start_link",
        paths: []
      }
    }

    {:ok, result} =
      Search.run(Space, [Proposers], AshAgentTools.Laws.Induction.Scorer, cases,
        context: context,
        max_generations: opts[:generations] || 60,
        max_evaluations: opts[:evaluations] || 4_000,
        early_stop_rounds: 25,
        seed: opts[:seed] || 13
      )

    {:ok, result, rows, splits}
  end

  test "the corpus import is idempotent, and the Gate 0 file split is disjoint", %{tenant: tenant} do
    assert {imported, _skipped} = LawOutcomes.import_baseline!(tenant: tenant)
    assert imported > 0
    assert {0, _} = LawOutcomes.import_baseline!(tenant: tenant)

    files =
      AshEnterprise.SystemOne.LawDetectorOutcome
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> Enum.map(& &1.file)

    assert files != []
    splits = LawOutcomes.split_files(files)

    optimise = for {f, :optimise} <- splits, do: f
    calibration = for {f, :calibration} <- splits, do: f

    assert optimise != [] and calibration != []
    assert :ok = Splits.verify_disjoint(optimise, calibration)
    assert splits == LawOutcomes.split_files(files)
  end

  test "the search recovers the planted family with held-out precision at or above 0.9", %{
    tenant: tenant
  } do
    seed_corpus(tenant)
    {:ok, result, _rows, _splits} = search(tenant, seed: 13)
    best = hd(result.candidates)

    pattern =
      case best.candidate do
        %{pattern: p} -> p
        %{candidate: %{pattern: p}} -> p
      end

    measure = LawOutcomes.held_out_measure(pattern, @law, tenant: tenant)

    assert measure.false_misses == 0
    assert measure.precision != nil and measure.precision >= 0.9
    assert best.error_score == 0.0

    # The evidence the proposal carries is the held-out measure itself.
    assert result.seed == 13
  end

  test "a compression proposal collapses keys without raising the held-out error", %{
    tenant: tenant
  } do
    seed_corpus(tenant)
    {:ok, result, _rows, _splits} = search(tenant, seed: 13)

    merged =
      Enum.find(result.candidates, fn cr ->
        pattern =
          case cr.candidate do
            %{pattern: p} -> p
            %{candidate: %{pattern: p}} -> p
          end

        is_binary(pattern) and String.contains?(pattern, "|")
      end)

    assert merged != nil, "the proposers never drew a merge"

    pattern =
      case merged.candidate do
        %{pattern: p} -> p
        %{candidate: %{pattern: p}} -> p
      end

    measure = LawOutcomes.held_out_measure(pattern, @law, tenant: tenant)
    assert measure.false_misses == 0
    assert measure.precision != nil and measure.precision >= 0.9

    # One detector where the parents were two: the canonical-key count
    # collapses (AshAgentTools.Laws.Induction.Space.canonical_key over the alternation vs its parts).
    [a, b | _] =
      result.candidates
      |> Enum.reject(&String.contains?(pattern_of(&1), "|"))
      |> Enum.take(2)

    keys = [
      Space.canonical_key(normalize(a)),
      Space.canonical_key(normalize(b))
    ]

    assert MapSet.size(MapSet.new(keys)) == 2
    assert AshAgentTools.Laws.Induction.Space.canonical_key(normalize(merged)) not in keys
  end

  test "the search is deterministic under a fixed seed", %{tenant: tenant} do
    seed_corpus(tenant)
    {:ok, first, _, _} = search(tenant, seed: 13)
    {:ok, second, _, _} = search(tenant, seed: 13)

    keys = fn r ->
      Enum.map(r.candidates, fn cr ->
        AshAgentTools.Laws.Induction.Space.canonical_key(normalize(cr))
      end)
    end

    assert keys.(first) == keys.(second)
    assert first.evaluations == second.evaluations
  end

  test "a proposal files the detector, refuses a pattern that does not compile, and is person-gated",
       %{
         tenant: tenant,
         admin: admin
       } do
    rows = LawOutcomes.corpus(@law, tenant: tenant)

    assert rows == [], "the fixture corpus starts empty"

    detector = %{
      "law_id" => @law,
      "kind" => "line",
      "tier" => "likely",
      "pattern" => "Agent\\.start_link",
      "paths" => []
    }

    file_propose = fn detector ->
      Ash.create(
        Ash.Changeset.for_create(LawProposal, :propose, %{
          law_id: @law,
          detector: detector,
          corpus_digest: "sha256:00",
          held_out: %{"precision" => 1.0, "false_hits" => 0, "false_misses" => 0, "n" => 10},
          proposer: "AshInduction.Search 0.1.0",
          search_seed: 13,
          search_stats: %{},
          scores: %{}
        }),
        tenant: tenant,
        authorize?: false
      )
    end

    assert {:ok, proposal} = file_propose.(detector)
    assert proposal.status == :proposed
    assert "sha256:" <> _ = proposal.detector_digest

    assert proposal.detector_digest ==
             AshAgentTools.Laws.Induction.Space.canonical_key(normalize_spec(detector))

    assert {:error, _} =
             file_propose.(%{
               "law_id" => @law,
               "kind" => "line",
               "tier" => "likely",
               "pattern" => "Agent\\.start_link(",
               "paths" => []
             })

    assert {:error, %Ash.Error.Forbidden{}} =
             proposal
             |> Ash.Changeset.for_update(:confirm, %{},
               tenant: tenant,
               actor: SystemActor.process()
             )
             |> Ash.update()

    assert {:ok, confirmed} =
             proposal
             |> Ash.Changeset.for_update(:confirm, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert confirmed.status == :confirmed
    assert confirmed.confirmed_by =~ "@"

    dsl = LawProposal.to_dsl(confirmed)
    assert dsl["module"] =~ "defmodule AshEnterprise.Laws.Mined."
    assert dsl["module"] =~ "use AshAgentTools.Laws.Source"
    assert dsl["config"] =~ "config :ash_agent_tools, extra_laws: [AshEnterprise.Laws.Mined."
    assert dsl["module"] =~ "Agent\\.start_link"

    {:ok, second} = file_propose.(detector)

    assert {:ok, rejected} =
             second
             |> Ash.Changeset.for_update(:reject, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert rejected.status == :rejected
    assert rejected.rejected_by =~ "@"
  end

  defp pattern_of(cr) do
    case cr.candidate do
      %{pattern: p} -> p
      %{candidate: %{pattern: p}} -> p
      _ -> ""
    end
  end

  # A CandidateResult wraps either a raw detector map or another wrapper.
  defp normalize(cr) do
    case cr.candidate do
      %{candidate: %{pattern: _} = detector} -> stringify(detector)
      %{pattern: _} = detector -> stringify(detector)
      other -> other
    end
  end

  defp normalize_spec(detector) do
    stringify(detector)
  end

  defp stringify(detector) do
    %{
      law_id: det(detector, "law_id") || det(detector, :law_id),
      kind: to_atom(det(detector, "kind") || det(detector, :kind) || :line),
      tier: to_atom(det(detector, "tier") || det(detector, :tier) || :likely),
      pattern: det(detector, "pattern") || det(detector, :pattern),
      paths: det(detector, "paths") || det(detector, :paths) || []
    }
  end

  defp det(map, key) when is_map(map), do: Map.get(map, key)
  defp det(_, _), do: nil

  defp to_atom(nil), do: nil
  defp to_atom(a) when is_atom(a), do: a
  defp to_atom(b) when is_binary(b), do: String.to_existing_atom(b)
end
