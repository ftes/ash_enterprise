defmodule AshEnterprise.Mdm.MatchRuleProposalTest do
  @moduledoc """
  S1-84: match-rule proposals from steward verdicts (ADR 0047: only a person
  adopts). A proposal holds a draft successor rule set learned by
  `AshMdm.Tuning`, replayed over the past verdicts through the tenant's band
  table before anyone can act on it; activating it is a person's act that goes
  through ash_mdm's own activation, and a proposal whose rule set has moved on
  cannot be activated.

  S1-108: the weights are learned from the tune side of a deterministic split
  of the verdicts and measured on the held-out side only; too few held-out
  verdicts is recorded as insufficient evidence, never a lift. The fixtures
  choose candidate ids by the side of the split they fall on, so every count is
  exact.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Mdm

  alias AshEnterprise.Mdm.{
    Banding,
    MatchCandidate,
    MatchLearning,
    MatchRuleProposal,
    MatchRuleSet
  }

  alias AshEnterprise.Platform.{Seeder, SystemActor}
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
    %{admin: admin, base: active_rule_set!(admin)}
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

  # A fresh candidate id on `side` of the verdict split.
  defp id_on(side),
    do:
      Stream.repeatedly(&Ash.UUID.generate/0)
      |> Enum.find(&(Split.side(&1, MatchLearning.split_options()) == side))

  # Decided pairs, as a steward's confirm or reject leaves them, on the given
  # side of the split. Seeded: the verdict machinery (merges, ledger rows) is
  # its own tests' subject.
  defp decided!(admin, side, spec) do
    for {status, email, name, count} <- spec, _ <- 1..count do
      Ash.Seed.seed!(
        MatchCandidate,
        %{
          id: id_on(side),
          organization_id: admin.tenant,
          staged_record_id: Ash.UUID.generate(),
          golden_resource: @golden,
          golden_id: Ash.UUID.generate(),
          score: Decimal.new("0.7"),
          band: :review,
          status: status,
          explanation: %{
            "email_exact" => %{"w" => "1.0", "c" => email},
            "name_fuzzy" => %{"w" => "1.0", "c" => name}
          }
        },
        tenant: admin.tenant
      )
    end
  end

  # Tuned on: the confirms always agree on the email and half on the name;
  # the rejects never on the email and mostly on the name.
  defp tune_history!(admin) do
    decided!(admin, :tune, [
      {:confirmed, "1", "1", 6},
      {:confirmed, "1", "0.5", 6},
      {:rejected, "0", "1", 8},
      {:rejected, "0", "0", 4}
    ])
  end

  # Held out: the same shape, 6 confirms and 5 rejects.
  defp held_out_history!(admin) do
    decided!(admin, :held_out, [
      {:confirmed, "1", "1", 3},
      {:confirmed, "1", "0.5", 3},
      {:rejected, "0", "1", 3},
      {:rejected, "0", "0", 2}
    ])
  end

  # Both sides, and one pair scored by rules this rule set does not have.
  defp history!(admin) do
    tune = tune_history!(admin)
    held_out = held_out_history!(admin)

    Ash.Seed.seed!(
      MatchCandidate,
      %{
        id: id_on(:tune),
        organization_id: admin.tenant,
        staged_record_id: Ash.UUID.generate(),
        golden_resource: @golden,
        golden_id: Ash.UUID.generate(),
        score: Decimal.new("0.9"),
        status: :confirmed,
        explanation: %{"rules" => [%{"rule" => "email_exact", "score" => "1.0"}]}
      },
      tenant: admin.tenant
    )

    %{tune: tune, held_out: held_out}
  end

  defp digest(candidates) do
    ids = candidates |> Enum.map(& &1.id) |> Enum.sort() |> Enum.join("\n")
    :sha256 |> :crypto.hash(ids) |> Base.encode16(case: :lower)
  end

  defp propose!(admin) do
    Mdm.propose_match_rules!(@golden, actor: SystemActor.proposer(), tenant: admin.tenant)
  end

  defp rule_set(id, admin),
    do: Ash.get!(MatchRuleSet, id, tenant: admin.tenant, authorize?: false)

  defp reload(proposal, admin),
    do: Ash.get!(MatchRuleProposal, proposal.id, tenant: admin.tenant, authorize?: false)

  describe "propose" do
    test "learns from the tune verdicts and measures on the held-out ones, with exact counts",
         %{admin: admin, base: base} do
      history = history!(admin)
      proposal = propose!(admin)

      assert proposal.status == :proposed
      assert proposal.base_rule_set_id == base.id

      # What would change: every replayed verdict, on both sides of the split. The
      # pair scored by other rules is not a verdict about these rules at all.
      assert Map.take(
               proposal.replay,
               ~w(verdicts replayed skipped changed toward_admit toward_omit flips)
             ) ==
               %{
                 "verdicts" => 35,
                 "replayed" => 35,
                 "skipped" => 0,
                 "changed" => 20,
                 "toward_admit" => 9,
                 "toward_omit" => 11,
                 "flips" => 0
               }

      # The measure: the held-out verdicts only.
      held = proposal.replay["held_out"]
      assert {proposal.held_out_n, proposal.held_out_evidence} == {11, :sufficient}
      assert {held["replayed"], held["minimum"], held["evidence"]} == {11, 10, "sufficient"}

      assert held["before"] == %{
               "admit" => 3,
               "review" => 6,
               "omit" => 2,
               "agree" => 5,
               "disagree" => 0,
               "precision" => "1.0000",
               "recall" => "0.5000"
             }

      assert held["after"]["recall"] == "1.0000"
      assert held["lift"] == %{"precision" => "0.0000", "recall" => "0.5000"}
      refute Map.has_key?(proposal.replay, "before")

      # The split it used, and what fell on each side.
      assert %{
               "seed" => "ash_enterprise.mdm.verdict_split.v1",
               "tune_percent" => 70,
               "held_out_percent" => 30,
               "minimum_held_out" => 10,
               "tune" => 24,
               "held_out" => 11
             } = proposal.replay["split"]

      assert proposal.replay["split"]["held_out_digest"] == digest(history.held_out)

      # Tuning saw only the tune side: 12 confirms and 12 rejects per rule, of
      # the 18 and 17 there are.
      assert Enum.map(proposal.tuning, &{&1["rule"], &1["matches"], &1["non_matches"]}) == [
               {"email_exact", 12, 12},
               {"name_fuzzy", 12, 12}
             ]

      assert proposal.verdicts_digest == digest(history.tune)

      assert length(proposal.changed_pairs) == 20
      assert Enum.count(proposal.changed_pairs, &(&1["set"] == "held_out")) == 6
      assert proposal.flips == 0

      assert Enum.map(proposal.tuning, &{&1["rule"], &1["status"], &1["weight_after"]}) == [
               {"email_exact", "proposed", 4.6439},
               {"name_fuzzy", "floored", 0.01}
             ]

      # The proposed rules are a draft successor, and nothing changes matching yet.
      draft = rule_set(proposal.rule_set_id, admin)
      assert {draft.status, draft.version, draft.root_id} == {:draft, 2, base.root_id || base.id}
      # The name says nothing the email does not, so the search drops it rather
      # than keep a rule at a weight that counts for nothing.
      assert Enum.map(draft.rules, & &1["name"]) == ["email_exact"]
      assert rule_set(base.id, admin).status == :active

      # The replay banded through the table the tenant bands with, and recorded no evaluation.
      assert {:ok, table} = Banding.definition(admin.tenant)
      assert proposal.band_table_id == table.id

      loaded =
        Ash.load!(proposal, [:flagged, :evidence_text, :changes_text],
          tenant: admin.tenant,
          authorize?: false
        )

      refute loaded.flagged

      # What a person reads: sentences computed from the replay and the two rule sets.
      assert loaded.evidence_text =~ "Learned from pairs people decided: 24."
      assert loaded.evidence_text =~ "Tested on decided pairs it did not learn from: 11."

      assert loaded.evidence_text =~
               "Decided pairs that move toward a match: 9. Away from one: 11."

      assert loaded.evidence_text =~ "It would undo no decision people made."
      assert loaded.changes_text == "Removed: a similar name no longer counts."
    end

    test "flags a proposal that would undo a steward-confirmed match", %{admin: admin} do
      history!(admin)
      # Two held-out confirms the email disagrees on: a steward matched them on the name.
      flipped = decided!(admin, :held_out, [{:confirmed, "0", "1", 2}])

      proposal = propose!(admin)

      assert {proposal.flips, proposal.replay["changed"]} == {2, 22}

      assert proposal.changed_pairs
             |> Enum.filter(& &1["flip"])
             |> Enum.map(
               &{&1["candidate_id"], &1["set"], &1["verdict"], &1["before"], &1["after"]}
             )
             |> Enum.sort() ==
               flipped
               |> Enum.map(&{&1.id, "held_out", "match", "review", "omit"})
               |> Enum.sort()

      assert proposal.replay["held_out"]["after"]["disagree"] == 2
      assert Ash.load!(proposal, :flagged, tenant: admin.tenant, authorize?: false).flagged
    end

    test "too few held-out verdicts is insufficient evidence, never a lift", %{admin: admin} do
      tune_history!(admin)
      decided!(admin, :held_out, [{:confirmed, "1", "1", 2}, {:rejected, "0", "0", 2}])

      proposal = propose!(admin)

      assert {proposal.held_out_n, proposal.held_out_evidence} == {4, :insufficient}

      assert Map.take(
               proposal.replay["held_out"],
               ~w(replayed minimum evidence before after lift)
             ) ==
               %{
                 "replayed" => 4,
                 "minimum" => 10,
                 "evidence" => "insufficient",
                 "before" => nil,
                 "after" => nil,
                 "lift" => nil
               }

      text =
        Ash.load!(proposal, :evidence_text, tenant: admin.tenant, authorize?: false).evidence_text

      refute text =~ "Tested on decided pairs it did not learn from"
      refute text =~ "agree"

      # The lift informs the person; it does not gate them.
      assert Mdm.activate_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant).status ==
               :activated
    end

    test "cannot learn from the verdicts it would be scored on", %{admin: admin} do
      # Every verdict is held out: nothing is left to learn from.
      decided!(admin, :held_out, [
        {:confirmed, "1", "1", 12},
        {:rejected, "0", "1", 12}
      ])

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden,
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "no judged pair can be replayed"
      assert Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false) == []
    end

    test "an empty verdict history proposes nothing", %{admin: admin, base: base} do
      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden,
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "no judged pair can be replayed"
      assert Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false) == []

      assert Ash.read!(MatchRuleSet, tenant: admin.tenant, authorize?: false)
             |> Enum.map(& &1.id) == [base.id]
    end

    test "is refused when no rule earned a new weight", %{admin: admin} do
      decided!(admin, :tune, [{:confirmed, "1", "1", 3}, {:rejected, "0", "0", 3}])

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden,
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "no rule earned a new weight"
      assert Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false) == []
    end
  end

  describe "activate" do
    test "a person activates it, which versions the rule set", %{admin: admin, base: base} do
      history!(admin)
      proposal = propose!(admin)

      activated =
        Mdm.activate_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant)

      assert activated.status == :activated
      assert rule_set(proposal.rule_set_id, admin).status == :active
      assert rule_set(base.id, admin).status == :retired
    end

    test "a non-person actor cannot activate it", %{admin: admin, base: base} do
      history!(admin)
      proposal = propose!(admin)

      for actor <- [SystemActor.system(), SystemActor.proposer(), SystemActor.ai()] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Mdm.activate_match_rule_proposal(proposal, actor: actor, tenant: admin.tenant)
      end

      assert reload(proposal, admin).status == :proposed
      assert rule_set(proposal.rule_set_id, admin).status == :draft
      assert rule_set(base.id, admin).status == :active
    end

    test "a person without the grant cannot activate it", %{admin: admin} do
      history!(admin)
      proposal = propose!(admin)
      reader = member!(admin, "Proposal reader", [{MatchRuleProposal, :read, :global}])

      assert {:error, %Ash.Error.Forbidden{}} =
               Mdm.activate_match_rule_proposal(proposal,
                 actor: reader.actor,
                 tenant: admin.tenant
               )

      assert rule_set(proposal.rule_set_id, admin).status == :draft
    end

    test "a stale proposal cannot be activated", %{admin: admin, base: base} do
      history!(admin)
      first = propose!(admin)
      second = propose!(admin)

      Mdm.activate_match_rule_proposal!(first, actor: admin.actor, tenant: admin.tenant)

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.activate_match_rule_proposal(second, actor: admin.actor, tenant: admin.tenant)

      assert Exception.message(error) =~ "no longer active"
      assert reload(second, admin).status == :proposed
      assert rule_set(second.rule_set_id, admin).status == :draft
      assert rule_set(first.rule_set_id, admin).status == :active
      assert rule_set(base.id, admin).status == :retired
    end

    test "a person rejects it and the active rules stay", %{admin: admin, base: base} do
      history!(admin)
      proposal = propose!(admin)

      rejected =
        Mdm.reject_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant)

      assert rejected.status == :rejected
      assert rule_set(base.id, admin).status == :active

      assert {:error, %Ash.Error.Invalid{}} =
               Mdm.activate_match_rule_proposal(rejected,
                 actor: admin.actor,
                 tenant: admin.tenant
               )
    end
  end
end
