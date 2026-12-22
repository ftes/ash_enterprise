defmodule AshEnterprise.SystemOne.InductionRefutationTest do
  @moduledoc """
  The refutation ledger (ADR 0096 counterexample loop): machinery-written,
  append-only, tenant-scoped, digests only. The suppression seam round-trips:
  a recorded refutation comes back as a canonical key, and `RulesSeparator`
  honours `except_keys` by dropping the refuted separator and counting it.
  """

  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Compliance.KycRules
  alias AshEnterprise.Induction.Refutations
  alias AshEnterprise.Induction.RulesSeparator

  @bundle KycRules.__bundle__()
  @space "rules_separator"

  setup do
    %{org_a: Ash.UUID.generate(), org_b: Ash.UUID.generate()}
  end

  defp cohort do
    in_group = for(i <- 1..10, do: "in-#{i}")
    out_group = for(i <- 1..10, do: "out-#{i}")

    triples =
      Enum.map(in_group, &{&1, :jurisdiction, :regulated}) ++
        for(i <- 1..5, do: {"out-#{i}", :jurisdiction, :domestic})

    {in_group, out_group, triples}
  end

  test "a recorded refutation is append-only and readable by key", %{org_a: org_a} do
    {in_group, out_group, triples} = cohort()

    {:ok, %{separators: [top | _]}} =
      RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

    key = Refutations.key_for(top.separator.predicates)
    assert String.starts_with?(key, "sha256:")

    row =
      Refutations.record!(@space, top.separator.predicates, "out-3",
        tenant: org_a,
        reason: "planted counterexample",
        lineage: %{seed: 0, generation: 1}
      )

    assert row.canonical_key == key
    assert row.refuting_case_ref == "out-3"
    assert row.space == @space

    assert Refutations.keys(@space, org_a) == MapSet.new([key])
  end

  test "the same candidate recorded as predicates or as a key lands on one key", %{org_a: org_a} do
    {in_group, out_group, triples} = cohort()

    {:ok, %{separators: [top | _]}} =
      RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

    key = Refutations.key_for(top.separator.predicates)

    Refutations.record!(@space, top.separator.predicates, "out-1", tenant: org_a)
    Refutations.record!(@space, key, "out-2", tenant: org_a)

    assert Refutations.keys(@space, org_a) == MapSet.new([key])
  end

  test "refutations are tenant-scoped", %{org_a: org_a, org_b: org_b} do
    Refutations.record!(@space, [{:has, :jurisdiction, :regulated}], "out-1", tenant: org_a)

    assert MapSet.size(Refutations.keys(@space, org_a)) == 1
    assert MapSet.size(Refutations.keys(@space, org_b)) == 0
  end

  test "except_keys drops the refuted separator and counts it", %{org_a: org_a} do
    {in_group, out_group, triples} = cohort()

    {:ok, %{separators: separators, stats: stats}} =
      RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

    assert stats[:excepted] == 0
    top = hd(separators)
    banned_key = Refutations.key_for(top.separator.predicates)

    Refutations.record!(@space, banned_key, "out-3",
      tenant: org_a,
      reason: "distinguishing example recorded by the steward"
    )

    {:ok, %{separators: filtered, stats: filtered_stats}} =
      RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group,
        except_keys: Refutations.keys(@space, org_a)
      )

    assert filtered_stats[:excepted] >= 1

    refute Enum.any?(filtered, fn sep ->
             Refutations.key_for(sep.separator.predicates) == banned_key
           end)

    # Advisory only: the ledger changed nothing about what the search itself saw.
    {:ok, %{separators: unfiltered}} =
      RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

    assert hd(unfiltered).separator.predicates == top.separator.predicates
  end

  test "key_for is deterministic and order-sensitive", _ctx do
    a = [{:has, :jurisdiction, :regulated}, {:has, :risk_tier, :high}]
    b = [{:has, :risk_tier, :high}, {:has, :jurisdiction, :regulated}]

    assert Refutations.key_for(a) == Refutations.key_for(a)
    refute Refutations.key_for(a) == Refutations.key_for(b)
  end
end
