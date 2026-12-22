defmodule AshEnterprise.Induction.ReviewTest do
  @moduledoc """
  S1's reviewer surface: a filed induction proposal as a queue item carrying
  the refutations the recorded examples already defeated, and the ADR 0076
  routing that can only offer questions the interview already asks.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Induction.Refutations
  alias AshEnterprise.Induction.Review
  alias AshEnterprise.SystemOne.{LawProposal, ReviewQueue}

  @space "laws"

  @detector %{
    "law_id" => "01",
    "kind" => "line",
    "tier" => "likely",
    "pattern" => "Agent\\.start_link",
    "paths" => []
  }

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  test "the queue surfaces a proposed detector with its recorded refutations", %{
    tenant: tenant
  } do
    proposal =
      LawProposal
      |> Ash.Changeset.for_create(:propose, %{
        law_id: "01",
        detector: @detector,
        corpus_digest: "sha256:corpus",
        held_out: %{"precision" => 1.0, "n" => 12},
        proposer: "test",
        search_seed: 13,
        search_stats: %{},
        scores: %{}
      })
      |> Ash.create!(tenant: tenant, authorize?: false)

    Refutations.record!(@space, @detector, "line-4",
      tenant: tenant,
      reason: "planted counterexample"
    )

    Refutations.record!(@space, %{"other" => "candidate"}, "line-9", tenant: tenant)

    assert {:ok, %{items: items}} =
             ReviewQueue.pending(kinds: [:induction_proposal], tenant: tenant)

    assert [item] = Enum.filter(items, &(&1.record.id == proposal.id))
    assert item.kind == :induction_proposal
    assert item.family == "laws"
    assert item.summary =~ "held-out precision 1.00"
    assert item.summary =~ "2 candidate refutation(s) recorded on this space"
    assert length(item.refutations) == 2

    assert item.refutations |> Enum.map(& &1.cases) |> Enum.sort() == [
             ["line-4"],
             ["line-9"]
           ]
  end

  test "refutations group by key, most-refuted first", %{tenant: tenant} do
    key = Refutations.key_for([{:has, :jurisdiction, :regulated}])
    Refutations.record!(@space, key, "out-3", tenant: tenant, reason: "planted")
    Refutations.record!(@space, key, "out-4", tenant: tenant)
    Refutations.record!(@space, [{:has, :risk, :high}], "out-7", tenant: tenant)

    assert [
             %{key: ^key, cases: ["out-3", "out-4"], count: 2, reasons: ["planted"]},
             %{count: 1}
           ] = Review.refutations(@space, tenant)
  end

  test "the interview route offers only questions it already asks", %{admin: admin} do
    # Nothing was asked: the disputed predicate is reported as unasked and
    # no interview gains a question (S1's kill criterion: no unasked
    # predicate ever enters an interview).
    assert %{asked: [], unasked: ["sanctions_cleared"]} =
             Review.route_questions([:sanctions_cleared], actor: admin.actor)
  end
end
