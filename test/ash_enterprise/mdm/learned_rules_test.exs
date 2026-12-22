defmodule AshEnterprise.Mdm.LearnedRulesTest do
  @moduledoc """
  The whole loop of learned match rules (ADR 0047, ADR 0054): stewards decide
  pairs, the nightly job files a proposal and nothing more, a person activates
  it, the pairs still waiting are scored again, and nothing merges on its own
  until a person certifies a band table for those rules.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Mdm.TestSupport
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Mdm

  alias AshEnterprise.Mdm.{
    Banding,
    LearnedRules,
    LearnMatchRulesWorker,
    MatchCandidate,
    MatchLearning,
    MatchObservation,
    MatchRuleProposal,
    MatchRuleSet,
    RescoreWorker
  }

  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.SystemOne.Banding.Resolver
  alias AshEnterprise.SystemOne.{BandTableCertification, BandTablePublication, CalibrationRun}
  alias AshEnterprise.SystemOne.BandTablePublication.CertifyAndPublish
  alias AshJudgments.Calibration.{FamilyConfig, ProposalDmn}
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

    platform = Seeder.seed_platform_organization()
    Banding.publish_seed_bands!(platform.id)
    admin = tenant!()

    %{admin: admin, platform: platform.id, base: rule_set!(admin)}
  end

  defp rule_set!(admin) do
    MatchRuleSet
    |> Ash.Changeset.for_create(:draft, %{golden_resource: @golden, rules: @rules},
      tenant: admin.tenant,
      authorize?: false
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: admin.tenant, actor: admin.actor)
    |> Ash.update!()
  end

  defp explanation(email, name),
    do: %{
      "email_exact" => %{"w" => "1.0", "c" => email},
      "name_fuzzy" => %{"w" => "1.0", "c" => name}
    }

  # What stewards decided: the email is the evidence, the name says little.
  defp decide!(admin, scale) do
    for {side, status, email, name, count} <- [
          {:tune, :confirmed, "1", "1", 6},
          {:tune, :confirmed, "1", "0.5", 6},
          {:tune, :rejected, "0", "1", 8},
          {:tune, :rejected, "0", "0", 4},
          {:held_out, :confirmed, "1", "1", 3},
          {:held_out, :confirmed, "1", "0.5", 3},
          {:held_out, :rejected, "0", "1", 3},
          {:held_out, :rejected, "0", "0", 2}
        ],
        _ <- 1..(count * scale) do
      Ash.Seed.seed!(
        MatchCandidate,
        %{
          id:
            Stream.repeatedly(&Ash.UUID.generate/0)
            |> Enum.find(&(Split.side(&1, MatchLearning.split_options()) == side)),
          organization_id: admin.tenant,
          staged_record_id: Ash.UUID.generate(),
          golden_resource: @golden,
          golden_id: Ash.UUID.generate(),
          score: Decimal.new("0.7"),
          band: :review,
          status: status,
          explanation: explanation(email, name)
        },
        tenant: admin.tenant
      )
    end
  end

  # A real pair waiting for a steward, scored by the rules in force.
  defp waiting!(admin, name, email, agreed) do
    {candidate, staged, golden} = staged_candidate!(admin.tenant, admin.user, name, email)

    # An import is opened by somebody; the fixture opens it as the machine.
    AshEnterprise.Mdm.ImportBatch
    |> Ash.get!(staged.batch_id, tenant: admin.tenant, authorize?: false)
    |> Ash.Seed.update!(%{created_by_id: admin.user.id})

    Ash.Seed.update!(staged, %{status: :review})
    {Ash.Seed.update!(candidate, %{explanation: agreed}), staged, golden}
  end

  test "a calibration score never rounds above the exact score" do
    for score <- ["0.99919352237168940933578502532", "0.5", "0", "1", "0.30000000000000001"] do
      exact = Decimal.new(score)
      p = LearnedRules.at_most(exact)
      refute Decimal.gt?(Decimal.from_float(p), exact), score
      assert_in_delta p, Decimal.to_float(exact), 1.0e-15
    end
  end

  defp reload(%module{id: id}, admin),
    do: Ash.get!(module, id, tenant: admin.tenant, authorize?: false)

  defp proposals(admin), do: Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false)

  defp learn!(admin), do: perform_job(LearnMatchRulesWorker, %{"tenant" => admin.tenant})

  defp activate!(admin) do
    decide!(admin, 3)
    assert :ok = learn!(admin)
    [proposal] = proposals(admin)

    Mdm.activate_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant)
    Ash.get!(MatchRuleSet, proposal.rule_set_id, tenant: admin.tenant, authorize?: false)
  end

  defp rescore!(rule_set, admin) do
    perform_job(RescoreWorker, %{"rule_set_id" => rule_set.id, "tenant" => admin.tenant})
  end

  describe "the nightly job" do
    test "fans out to the tenants with active rules", %{admin: admin} do
      assert :ok = perform_job(LearnMatchRulesWorker, %{})
      assert_enqueued(worker: LearnMatchRulesWorker, args: %{"tenant" => admin.tenant})
    end

    test "files one proposal, changes no matching, and files nothing twice", ctx do
      %{admin: admin, base: base} = ctx
      decide!(admin, 3)

      assert :ok = learn!(admin)
      assert [%{status: :proposed, automatic: true} = proposal] = proposals(admin)
      assert reload(base, admin).status == :active

      assert :ok = learn!(admin)
      assert [%{id: id}] = proposals(admin)
      assert id == proposal.id

      # A change a person declined is not asked again.
      Mdm.reject_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant)
      assert :ok = learn!(admin)
      assert [%{status: :rejected}] = proposals(admin)
    end

    test "with nothing decided it files nothing, and that is a success", %{admin: admin} do
      assert :ok = learn!(admin)
      assert proposals(admin) == []
    end
  end

  describe "after a person activates learned rules" do
    test "the waiting pairs are scored again, and none merges before a table is certified",
         %{admin: admin, base: base} do
      {same, _staged, _golden} =
        waiting!(admin, "Ann Dup", "ann@x.test", explanation("1", "0.5"))

      {different, staged, golden} =
        waiting!(admin, "Bob Dup", "bob@x.test", explanation("0", "1"))

      [decided | _] = decide!(admin, 1)
      rules = activate!(admin)

      assert_enqueued(worker: RescoreWorker, args: %{"rule_set_id" => rules.id})
      assert :ok = rescore!(rules, admin)

      # The table would admit this score. The rules have not earned that yet.
      same = reload(same, admin)
      assert {:ok, :admit} = Banding.band(same.score, admin.tenant)
      assert {same.status, same.band} == {:pending, :review}
      assert same.rule_set_hash == rules.content_hash
      refute LearnedRules.may_admit?(rules.content_hash, admin.tenant)
      assert LearnedRules.may_admit?(base.content_hash, admin.tenant)

      # What they read as different leaves the queue, and stands alone.
      assert {reload(different, admin).status, reload(different, admin).band} ==
               {:superseded, :omit}

      assert reload(staged, admin).status == :created
      refute reload(golden, admin).merged

      # A pair somebody decided stays as they left it.
      assert Map.take(reload(decided, admin), [:status, :score, :rule_set_hash, :band]) ==
               Map.take(decided, [:status, :score, :rule_set_hash, :band])
    end

    test "a certified table lets them merge, and only the rules it was certified for",
         %{admin: admin, platform: platform} do
      shrink_family!()

      {same, staged, _golden} =
        waiting!(admin, "Ann Dup", "ann@x.test", explanation("1", "0.5"))

      rules = activate!(admin)
      assert :ok = rescore!(rules, admin)
      assert reload(same, admin).status == :pending

      # The evidence is there to certify, from decisions the rules never saw.
      assert [%{result: :proposed_table} = run] =
               Ash.read!(CalibrationRun, tenant: admin.tenant, authorize?: false)

      assert run.model_digest == "sha256:" <> rules.content_hash
      assert run.n == 33

      # Nothing new was decided, so there is nothing new to record.
      assert {:ok, nil} = LearnedRules.record_evidence(rules, admin.tenant)

      certify!(run, admin, platform)
      assert LearnedRules.certified?(rules.content_hash, admin.tenant)
      refute LearnedRules.certified?(String.duplicate("0", 64), admin.tenant)

      # The next run of the job reaches the pair that was waiting.
      assert :ok = rescore!(rules, admin)
      # The pair is just like the weakest one confirmed: the threshold is its own score.
      assert {reload(same, admin).status, reload(same, admin).band} == {:auto_merged, :admit}
      assert reload(staged, admin).status == :merged
    end

    test "rules that were replaced rescore nothing", %{admin: admin, base: base} do
      {waiting, _staged, _golden} =
        waiting!(admin, "Ann Dup", "ann@x.test", explanation("1", "0.5"))

      activate!(admin)
      assert :ok = rescore!(base, admin)
      assert reload(waiting, admin).rule_set_hash == nil
    end
  end

  # The family's policy data, shrunk for a test (law 5: config, not code).
  defp shrink_family! do
    AshEnterprise.SystemOne.Support.put_family!(MatchObservation.family(), %{
      min_n: 4,
      min_n_per_class: nil,
      alpha: 0.2,
      max_age_days: 90,
      max_admitted_yes_risk: 0.8,
      min_n_yes: 2
    })
  end

  # A person certifies the run's table and it is published, as the band-table
  # surface does it.
  defp certify!(run, admin, platform) do
    family = MatchObservation.family()
    key = Resolver.band_table_key(family)

    {:ok, xml} =
      ProposalDmn.render(run.proposed_band_table,
        score_input: CertifyAndPublish.score_inputs(run),
        low_band: FamilyConfig.low_band(family)
      )

    draft =
      Definition.create!(%{key: key, name: "MDM match bands (earned)", xml: xml},
        authorize?: false,
        tenant: platform
      )

    certification =
      BandTableCertification
      |> Ash.Changeset.for_create(
        :record,
        %{
          definition_key: key,
          definition_version: to_string(draft.version),
          content_hash: draft.content_hash,
          family: family,
          calibration_run_id: run.id,
          certified_by: to_string(admin.user.email)
        },
        actor: admin.actor,
        tenant: admin.tenant
      )
      |> Ash.create!()

    assert {:ok, %{status: :published}} =
             BandTablePublication.publish(
               Map.take(run, [:family, :model_digest, :runtime_version, :region]),
               certification,
               run,
               actor: SystemActor.process(),
               tenant: platform
             )
  end
end
