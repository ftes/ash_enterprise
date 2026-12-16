defmodule AshEnterprise.Mdm.MatchLearningTest do
  @moduledoc """
  What this host tells `AshMdm.Learning`: the split every proposal shares, what
  a candidate stores so a later rule set can be replayed on it, and which rule
  set a decided pair speaks about. The replay and its measure are ash_mdm's own
  tests' subject.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Mdm.{MatchCandidate, MatchLearning, MatchRuleSet}
  alias AshMdm.Tuning.Split

  describe "the verdict split" do
    defp side(id), do: Split.side(id, MatchLearning.split_options())

    test "fixed ids land on the side they had under the host's own split (S1-114)" do
      # Pinned from AshEnterprise.Mdm.VerdictSplit before it moved into ash_mdm:
      # proposals recorded under this seed keep their split.
      held_out = ~w(000000000001 000000000004 000000000005 000000000008 000000000009 000000000012)

      for i <- 1..12 do
        suffix = String.pad_leading(Integer.to_string(i), 12, "0")
        expected = if suffix in held_out, do: :held_out, else: :tune
        assert side("00000000-0000-4000-8000-" <> suffix) == expected, suffix
      end
    end

    test "the recorded split names the seed, the shares and the minimum" do
      assert %{
               "seed" => "ash_enterprise.mdm.verdict_split.v1",
               "held_out_percent" => 30,
               "tune_percent" => 70,
               "minimum_held_out" => 10
             } = Split.describe(MatchLearning.split_options())
    end
  end

  describe "judge/3" do
    test "stores outcomes a later rule can be scored on, and never a value" do
      rules = [%{"name" => "email", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}]

      staged = %{"name" => "Ann Example", "email" => "ann@x.test", "person_id" => "p-1"}
      golden = %{"name" => "Ann Exmaple", "email" => "ann@x.test", "person_id" => "p-2"}

      judged = MatchLearning.judge(%MatchRuleSet{rules: rules, content_hash: "h"}, staged, golden)

      assert Decimal.equal?(judged.score, 1)
      assert judged.rule_set_hash == "h"

      stored = inspect({judged.explanation, judged.comparisons})
      refute stored =~ "Ann"
      refute stored =~ "x.test"
      # The people source's own ids are not evidence about who somebody is.
      refute stored =~ "person_id"

      # The name was compared though no rule reads it, so a name rule can be tried.
      with_name =
        rules ++
          [
            %{
              "name" => "name",
              "kind" => "fuzzy",
              "field" => "name",
              "algorithm" => "jaro",
              "weight" => 1.0
            }
          ]

      assert {:ok, {score, _explanation}} =
               AshMdm.Match.rescore(%{rules: with_name}, judged.explanation,
                 scored_by: rules,
                 comparisons: judged.comparisons
               )

      {live, _explanation} = AshMdm.Match.score(%{rules: with_name}, staged, golden)
      assert_in_delta Decimal.to_float(score), Decimal.to_float(live), 0.001
    end
  end

  describe "verdicts/3" do
    test "a pair speaks only about the rule set that scored it" do
      admin = tenant!()
      import_rules = rule_set!(admin, "AshEnterprise.Canonical.Person", "email_exact")
      people_rules = rule_set!(admin, "AshEnterprise.Canonical.Person#people", "email_same")

      by_hash = decided!(admin, :confirmed, "email_exact", import_rules.content_hash)
      by_names = decided!(admin, :rejected, "email_exact", nil)
      _other_set = decided!(admin, :confirmed, "email_same", people_rules.content_hash)
      _unknown = decided!(admin, :confirmed, "email_exact", String.duplicate("0", 64))
      _undecided = decided!(admin, :pending, "email_exact", import_rules.content_hash)

      verdicts = MatchLearning.verdicts("AshEnterprise.Canonical.Person", "", admin.tenant)

      assert verdicts |> Enum.map(&{&1.id, &1.verdict, &1.measure?}) |> Enum.sort() ==
               Enum.sort([{by_hash.id, :match, true}, {by_names.id, :non_match, true}])
    end
  end

  defp rule_set!(admin, golden_resource, rule) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      %{
        golden_resource: golden_resource,
        rules: [%{"name" => rule, "kind" => "exact", "fields" => ["email"], "weight" => 1.0}]
      },
      tenant: admin.tenant,
      authorize?: false
    )
    |> Ash.create!()
  end

  defp decided!(admin, status, rule, hash) do
    Ash.Seed.seed!(
      MatchCandidate,
      %{
        organization_id: admin.tenant,
        staged_record_id: Ash.UUID.generate(),
        golden_resource: "AshEnterprise.Canonical.Person",
        golden_id: Ash.UUID.generate(),
        score: Decimal.new("1"),
        status: status,
        rule_set_hash: hash,
        explanation: %{rule => %{"w" => "1.0", "c" => "1"}}
      },
      tenant: admin.tenant
    )
  end
end
