defmodule AshEnterprise.Induction.RulesSeparatorTest do
  @moduledoc """
  Phase 0 (ADR 0096): the induction kernel recovers planted `ash_rules`
  separators over synthetic cohorts drawn from the real KYC fact schema, and
  its counts match `AshRules.Evaluator.Set`'s own partition exactly. The
  search is read-only and advisory: nothing here touches a bundle, revision,
  finding or evaluation.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Compliance.KycRules
  alias AshEnterprise.Induction.RulesSeparator

  @bundle KycRules.__bundle__()

  # --- synthetic cohorts; each returns {in_group, out_group, triples} ---------

  defp subjects(prefix, n), do: for(i <- 1..n, do: "#{prefix}-#{i}")

  # Planted: has(:jurisdiction, :regulated). Some out-group members carry
  # :domestic; the rest carry no jurisdiction fact at all.
  defp cohort_one do
    in_group = subjects("in", 10)
    out_group = subjects("out", 10)

    triples =
      Enum.map(in_group, &{&1, :jurisdiction, :regulated}) ++
        for(i <- 1..5, do: {"out-#{i}", :jurisdiction, :domestic})

    {in_group, out_group, with_filler(in_group, out_group, triples)}
  end

  # Planted: has(:jurisdiction, :regulated) AND has(:risk_tier, :high).
  defp cohort_two do
    in_group = subjects("in", 10)
    out_group = subjects("out", 10)

    triples =
      Enum.flat_map(in_group, fn s ->
        [{s, :jurisdiction, :regulated}, {s, :risk_tier, :high}]
      end)

    triples =
      triples ++
        Enum.flat_map(out_group, fn s ->
          i = String.to_integer(String.slice(s, 4..-1//1))

          cond do
            i <= 4 -> [{s, :jurisdiction, :regulated}, {s, :risk_tier, :low}]
            i <= 7 -> [{s, :jurisdiction, :domestic}, {s, :risk_tier, :high}]
            true -> [{s, :jurisdiction, :domestic}, {s, :risk_tier, :low}]
          end
        end)

    {in_group, out_group, with_filler(in_group, out_group, triples)}
  end

  # Planted: neg(:review_completed, true) under missing: :no_fact — the
  # in-group has no review recorded, the out-group all do.
  defp cohort_neg do
    in_group = subjects("in", 10)
    out_group = subjects("out", 10)
    triples = Enum.map(out_group, &{&1, :review_completed, true})
    {in_group, out_group, with_filler(in_group, out_group, triples)}
  end

  # Planted: has(:sanctions_cleared, true) under missing: :unknown — 40% of
  # each cohort has no screening fact at all, and no probe may fold them into
  # in or out.
  defp cohort_unknown do
    in_group = subjects("in", 10)
    out_group = subjects("out", 10)

    triples =
      for(i <- 1..6, do: {"in-#{i}", :sanctions_cleared, true}) ++
        for(i <- 1..6, do: {"out-#{i}", :sanctions_cleared, false})

    {in_group, out_group, with_filler(in_group, out_group, triples)}
  end

  # The set evaluator's universe is the subjects present in the fact source,
  # so every cohort member carries one uniform, non-separating fact.
  defp with_filler(in_group, out_group, triples) do
    triples ++ Enum.map(in_group ++ out_group, &{&1, :status, :active})
  end

  # Each planted separator with the error its honest counts earn: the
  # unknown-cohort rule leaves 4 subjects unknown on each side, and unknown
  # costs half.
  # Predicate names and one_of values in the prepared evidence speak strings:
  # `AshRules.Facts.prepare/2` normalises them to the wire form.
  defp planted_cohorts do
    [
      {cohort_one(), [{:has, "jurisdiction", "regulated"}], 0.0},
      {cohort_two(), [{:has, "jurisdiction", "regulated"}, {:has, "risk_tier", "high"}], 0.0},
      {cohort_neg(), [{:neg, "review_completed", true}], 0.0},
      {cohort_unknown(), [{:has, "sanctions_cleared", true}], 4.0}
    ]
  end

  describe "explain_cohort/5" do
    test "recovers planted 1- and 2-predicate rules with exact AshRules.Evaluator.Set parity" do
      for {{in_group, out_group, triples}, planted_predicates, expected_error} <-
            planted_cohorts() do
        {:ok, %{separators: separators} = result} =
          RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

        assert result[:advisory?] == true

        top = Enum.find(separators, &(&1.separator.predicates == planted_predicates))

        assert top,
               "expected a separator #{inspect(planted_predicates)} among " <>
                 inspect(Enum.map(separators, & &1.separator.predicates))

        assert top.separator.error_score == expected_error

        # Every separator's kernel counts equal the set evaluator's partition.
        Enum.each(separators, fn entry ->
          {:ok, %{counts: counts}} =
            RulesSeparator.verify_parity(@bundle, entry.predicates, triples, in_group, out_group)

          assert counts.ingroup.in == entry.separator.ingroup_in
          assert counts.ingroup.out == entry.separator.ingroup_out
          assert counts.ingroup.unknown == entry.separator.ingroup_unknown
          assert counts.outgroup.in == entry.separator.outgroup_in
          assert counts.outgroup.out == entry.separator.outgroup_out
          assert counts.outgroup.unknown == entry.separator.outgroup_unknown
        end)
      end
    end

    test "absence under missing: :unknown stays unknown on both cohorts" do
      {in_group, out_group, triples} = cohort_unknown()

      {:ok, %{separators: separators}} =
        RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

      has_true =
        Enum.find(separators, &(&1.separator.predicates == [{:has, "sanctions_cleared", true}]))

      assert has_true.separator.ingroup_in == 6
      assert has_true.separator.ingroup_unknown == 4
      assert has_true.separator.outgroup_unknown == 4
      assert has_true.separator.outgroup_out == 6
      assert has_true.separator.error_score == 4.0

      {:ok, %{counts: counts}} =
        RulesSeparator.verify_parity(@bundle, has_true.predicates, triples, in_group, out_group)

      assert counts.ingroup.unknown == 4
      assert counts.outgroup.unknown == 4
    end

    test "uncorrelated cohorts hand their mass to the out-of-model share" do
      in_group = subjects("in", 10)
      out_group = subjects("out", 10)

      # Identical fact distributions on both sides: no probe separates, and a
      # steep predicate cost keeps every real separator below the chance-level
      # dummy.
      triples = Enum.map(in_group ++ out_group, &{&1, :jurisdiction, :regulated})

      {:ok, %{posterior: posterior}} =
        RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group, predicate_cost: 5.0)

      assert posterior.calibrated? == false
      # The pledge is structural, not a comment: the kernel's posterior arrives
      # uncalibrated, whatever the cohort looks like.
      assert %AshInduction.Posterior{calibrated?: false, entries: [_ | _]} = posterior
      assert posterior.unknown_share > 0.5
    end

    test "uncompilable candidates are dropped and counted, never widened" do
      # Some subjects carry :open_remedications (an :integer fact with
      # missing: :no_fact); the synthesized `false` probe for it cannot
      # type-check against the schema, so it is dropped and counted.
      in_group = subjects("in", 6)
      out_group = subjects("out", 6)

      triples =
        Enum.map(in_group, &{&1, :jurisdiction, :regulated}) ++
          [{"in-1", :open_remedications, 2}]

      {:ok, %{stats: stats}} =
        RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

      assert stats.uncompilable >= 1
    end

    test "is deterministic" do
      {in_group, out_group, triples} = cohort_two()

      {:ok, first} = RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)
      {:ok, second} = RulesSeparator.explain_cohort(@bundle, triples, in_group, out_group)

      assert first == second
    end

    test "refuses what the evaluator refuses" do
      {in_group, out_group, triples} = cohort_one()

      assert {:error, {:overlapping_cohorts, _}} =
               RulesSeparator.explain_cohort(@bundle, triples, in_group, Enum.take(in_group, 2))

      assert {:error, _} = RulesSeparator.explain_cohort(@bundle, [{"x", :nope, 1}], ["x"], ["y"])
      assert {:error, _} = RulesSeparator.explain_cohort(@bundle, :not_facts, in_group, out_group)
    end
  end
end
