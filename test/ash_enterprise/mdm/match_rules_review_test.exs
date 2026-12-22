defmodule AshEnterprise.Mdm.MatchRulesReviewTest do
  @moduledoc """
  AST-209: the match-rule search keeps its walk, and the induction review reads
  (the queue, the matrix, the case that would tell most) read it like any other
  space's. Its cases are the tune side's pairs: decided ones settled, waiting
  ones open. No held-out pair and no pair drawn for a random check is shown.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import AshEnterprise.Test.InductionFixtures, only: [walker!: 3, as: 1]

  require Ash.Query

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Induction.ReviewSpace
  alias AshEnterprise.Mdm
  alias AshEnterprise.Mdm.{Banding, MatchCandidate, MatchLearning, MatchRuleSet}
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.InductionCheckpoint
  alias AshMdm.Tuning.Split

  @golden "AshEnterprise.Canonical.Person"

  @rules [
    %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
    %{
      "name" => "name_fuzzy",
      "kind" => "fuzzy",
      "field" => "name",
      "algorithm" => "jaro",
      "weight" => 1.0
    }
  ]

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    Banding.publish_seed_bands!(Seeder.seed_platform_organization().id)

    admin = tenant!()
    base = active_rule_set!(admin)

    # A pair is read only where its golden is (ADR 0017's existence rule), and
    # Person is owner-only: every pair names one person the reviewer owns.
    reviewer =
      walker!(admin, "Reviewer", [
        {MatchCandidate, :read, :global},
        {Person, :read, :basic},
        {AshEnterprise.Mdm.MatchRuleProposal, :read, :global}
      ])

    pairs = history!(admin, golden!(admin, reviewer))
    _ = Mdm.propose_match_rules(@golden, actor: SystemActor.proposer(), tenant: admin.tenant)

    %{admin: admin, base: base, pairs: pairs, reviewer: reviewer}
  end

  defp active_rule_set!(admin) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      %{golden_resource: @golden, rules: @rules, survivorship: %{"default" => "non_null"}},
      tenant: admin.tenant,
      authorize?: false
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: admin.tenant, actor: admin.actor)
    |> Ash.update!()
  end

  defp golden!(admin, owner) do
    Person
    |> Ash.Changeset.for_create(:upsert_from_source, %{
      name: "Ada Golden",
      email: "ada-#{System.unique_integer([:positive])}@example.com",
      owner_id: owner.user.id,
      owning_business_unit_id: owner.user.owning_business_unit_id
    })
    |> Ash.create!(tenant: admin.tenant, authorize?: false)
  end

  defp id_on(side),
    do:
      Stream.repeatedly(&Ash.UUID.generate/0)
      |> Enum.find(&(Split.side(&1, MatchLearning.split_options()) == side))

  defp pair!(admin, golden, side, status, {email, name}, extra \\ %{}) do
    Ash.Seed.seed!(
      MatchCandidate,
      Map.merge(
        %{
          id: id_on(side),
          organization_id: admin.tenant,
          staged_record_id: Ash.UUID.generate(),
          golden_resource: @golden,
          golden_id: golden.id,
          score: Decimal.new("0.7"),
          band: :review,
          status: status,
          explanation: %{
            "email_exact" => %{"w" => "1.0", "c" => email},
            "name_fuzzy" => %{"w" => "1.0", "c" => name}
          }
        },
        extra
      ),
      tenant: admin.tenant
    )
  end

  # Decided pairs on both sides, as in the proposal tests; pairs waiting for a
  # steward on both sides; and one waiting pair drawn for a random check.
  defp history!(admin, golden) do
    pair! = &pair!(admin, golden, &1, &2, &3)

    decided = fn side, spec ->
      for {status, said, count} <- spec, _ <- 1..count, do: pair!.(side, status, said)
    end

    tune =
      decided.(:tune, [
        {:confirmed, {"1", "1"}, 6},
        {:confirmed, {"1", "0.5"}, 6},
        {:rejected, {"0", "1"}, 8},
        {:rejected, {"0", "0"}, 4}
      ])

    held_out =
      decided.(:held_out, [
        {:confirmed, {"1", "1"}, 3},
        {:confirmed, {"1", "0.5"}, 3},
        {:rejected, {"0", "1"}, 3},
        {:rejected, {"0", "0"}, 2}
      ])

    %{
      tune: tune,
      held_out: held_out,
      waiting: for(said <- [{"1", "0.5"}, {"0", "1"}], do: pair!.(:tune, :pending, said)),
      waiting_held_out: pair!.(:held_out, :pending, {"1", "0.5"}),
      audited: pair!(admin, golden, :tune, :pending, {"1", "0.5"}, %{audit_of: :admit})
    }
  end

  defp ids(rows), do: MapSet.new(rows, & &1.id)

  test "the search's walk is kept, finished, starting from the rules in force", ctx do
    %{admin: admin, base: base} = ctx

    [walk] =
      InductionCheckpoint
      |> Ash.Query.filter(space == "match_rules")
      |> Ash.read!(tenant: admin.tenant, authorize?: false)

    assert walk.status == :completed
    assert walk.stop_reason in ~w(budget_exhausted early_stop generations_exhausted)
    assert String.starts_with?(walk.run_ref, "match_rules:#{base.id}:")
    assert walk.state["base"]["id"] == base.id
    assert walk.state["base"]["rules"] == base.rules
    # The best 100, and the rules in force as the baseline.
    assert length(walk.state["evaluated"]) in 1..101
    assert Enum.any?(walk.state["evaluated"], &(&1["candidate"] == base.rules))

    # What each pair scored stays out of it.
    refute inspect(walk.state, limit: :infinity) =~ "pair_scores"
  end

  test "its cases are the tune side's pairs, decided ones settled and waiting ones open", ctx do
    %{pairs: pairs, reviewer: reviewer} = ctx
    assert {:ok, rows} = SystemOne.review_queue(%{space: "match_rules"}, as(reviewer))

    assert MapSet.new(rows, & &1.case_ref) == MapSet.union(ids(pairs.tune), ids(pairs.waiting))

    said = Map.new(rows, &{&1.case_ref, {&1.recorded, &1.status}})

    for pair <- pairs.tune do
      recorded = if pair.status == :confirmed, do: "match", else: "no_match"
      assert said[pair.id] == {recorded, :settled}
    end

    for pair <- pairs.waiting, do: assert(said[pair.id] == {nil, :open})
  end

  test "the rules in force answer each case with the band they give; a pair left to a steward has none",
       ctx do
    %{admin: admin, base: base, pairs: pairs} = ctx

    [walk] =
      InductionCheckpoint
      |> Ash.Query.filter(space == "match_rules")
      |> Ash.read!(tenant: admin.tenant, authorize?: false)

    cases = Map.new(ReviewSpace.cases("match_rules", [], walk), &{&1.ref, &1})

    for pair <- pairs.tune ++ pairs.waiting do
      expected =
        case {pair.explanation["email_exact"]["c"], pair.explanation["name_fuzzy"]["c"]} do
          {"1", "1"} -> "match"
          {"0", "0"} -> "no_match"
          # 0.75 and 0.5: the review band.
          _review -> nil
        end

      assert {:ok, ^expected} =
               ReviewSpace.answer("match_rules", cases[pair.id], %{candidate: base.rules})
    end
  end

  test "the matrix holds every case for each candidate, each cell standing as its answer does",
       ctx do
    %{pairs: pairs, reviewer: reviewer} = ctx
    assert {:ok, cells} = SystemOne.candidate_outcomes(%{space: "match_rules"}, as(reviewer))

    refs = MapSet.union(ids(pairs.tune), ids(pairs.waiting))
    by_candidate = Enum.group_by(cells, & &1.candidate_key)
    assert map_size(by_candidate) in 1..20

    for {_key, row} <- by_candidate, do: assert(MapSet.new(row, & &1.case_ref) == refs)

    for cell <- cells do
      expected =
        cond do
          cell.text == nil -> :unknown
          cell.recorded == nil -> :proposed
          cell.text == cell.recorded -> :agrees
          true -> :contradicts
        end

      assert cell.state == expected
    end
  end

  test "the candidate a proposal was filed for shows it, under the same key", ctx do
    %{admin: admin, reviewer: reviewer} = ctx

    assert [%{status: :proposed, change_key: filed}] =
             Ash.read!(AshEnterprise.Mdm.MatchRuleProposal,
               tenant: admin.tenant,
               authorize?: false
             )

    assert {:ok, cells} = SystemOne.candidate_outcomes(%{space: "match_rules"}, as(reviewer))
    assert Enum.any?(cells, &(&1.candidate_key == filed and &1.filed == :proposed))
  end

  test "the pair that would tell most is one waiting on the tune side", ctx do
    %{pairs: pairs, reviewer: reviewer} = ctx

    assert {:ok, found} =
             SystemOne.most_informative_case(%{space: "match_rules"}, as(reviewer))

    if found.case_ref,
      do: assert(found.case_ref in Enum.map(pairs.waiting, & &1.id)),
      else: assert(found.none_because in [:no_case_tells_them_apart, :no_candidate])
  end

  test "a reader who may not read the pairs is not shown the walk", %{admin: admin} do
    walker = walker!(admin, "Walker", [])
    assert {:error, _refused} = SystemOne.review_queue(%{space: "match_rules"}, as(walker))
  end
end
