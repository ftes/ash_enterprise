defmodule AshEnterprise.Compliance.RuleTrialTest do
  @moduledoc """
  A draft rule set is measured against the recorded evaluations, a person acknowledges each
  flip, and only then does it go into force (ADR 0077). Nothing errored, missing, unknown,
  stale or malformed reads as a pass.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.RuleTrialFixtures

  alias AshCompliance.Resources.{ComplianceEvaluation, PolicyOverride}
  alias AshEnterprise.Compliance

  alias AshEnterprise.Compliance.{
    EventLog,
    RuleTrial,
    RuleTrialAcknowledgement,
    RuleTrialFlip
  }

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Test.DailyFixtures

  require Ash.Query

  @zero %{
    pass_to_fail: 0,
    fail_to_pass: 0,
    known_to_unknown: 0,
    unknown_to_known: 0,
    unreproducible: 0,
    failed: 0,
    same_answer: 0,
    unchanged: 0
  }

  setup do
    world!()
  end

  defp counts(trial), do: Map.new(trial.counts, fn {k, n} -> {to_string(k), n} end)

  defp expected(counts),
    do: @zero |> Map.merge(Map.new(counts)) |> Map.new(fn {k, n} -> {to_string(k), n} end)

  defp error({:error, error}), do: Exception.message(error)

  defp put(trial, ctx, opts \\ []),
    do: Compliance.put_rule_set_into_force(trial, opts ++ ctx.opts)

  defp refusal(trial, ctx), do: Ash.load!(trial, :refusal, ctx.opts).refusal

  # An evaluation like a recorded one, whose event is gone.
  defp unreproducible!(ctx, attrs \\ %{}) do
    evaluation =
      Enum.find(
        evaluations(ctx.org),
        &(&1.subject_id == "1" and &1.control_id == "trial.contact")
      )

    evaluation
    |> Map.take([
      :organization_id,
      :control_id,
      :subject_type,
      :bundle_hash,
      :bundle_revision,
      :evaluator,
      :compiler_version,
      :outcome,
      :fact_snapshot_hash,
      :rule_ids,
      :evaluated_at
    ])
    |> Map.merge(%{subject_id: "9", source_event_id: "999999999"})
    |> Map.merge(attrs)
    |> then(&Ash.create!(ComplianceEvaluation, &1, authorize?: false))
  end

  # What both acts that rest on a report answer, and what the page is told.
  defp refused_everywhere(trial, ctx, text) do
    assert error(put(trial, ctx)) =~ text
    assert refusal(trial, ctx) =~ text

    for flip <- Enum.take(flips(trial, ctx), 1),
        do: assert(error(Compliance.acknowledge_flip(flip.id, %{}, ctx.opts)) =~ text)

    assert revision!(trial.rule_set_revision_id).status != :active
  end

  describe "measuring" do
    test "types each flip and counts every kind", ctx do
      {draft, trial} = measured!(ctx, :both)

      assert counts(trial) ==
               expected(pass_to_fail: 2, fail_to_pass: 2, unknown_to_known: 1, unchanged: 0)
               |> Map.merge(Map.take(counts(trial), ["same_answer"]))

      assert %{revision_name: "trial-rules", revision: "2", error: nil} = trial
      assert trial.measured_by_id == ctx.user.id
      assert trial.rule_set_revision_id == draft.id
      assert trial.candidate_hash == draft.content_hash
      assert sample(trial) == %{"taken" => 6, "cap" => 500, "truncated" => false, "outside" => 0}

      found =
        for flip <- flips(trial, ctx),
            do: {flip.kind, flip.control_id, flip.subject_id, flip.severity, flip.high_severity}

      assert found == [
               {:pass_to_fail, "trial.contact", "1", :low, false},
               {:pass_to_fail, "trial.contact", "3", :low, false},
               {:fail_to_pass, "trial.identity", "2", :high, true},
               {:fail_to_pass, "trial.contact", "2", :low, false},
               {:unknown_to_known, "trial.identity", "3", :high, true}
             ]
    end

    test "a draft that changes nothing has no flip", ctx do
      {_draft, trial} = measured!(ctx, :same)
      assert counts(trial) == expected(unchanged: 6)
      assert flips(trial, ctx) == []
      assert refusal(trial, ctx) == nil
    end

    test "keeps no warning when the rule sets leave nothing to their order", ctx do
      {_draft, trial} = measured!(ctx, :same)
      assert trial.warnings == []
    end

    test "keeps what the rule sets would leave to their order with the draft in force", ctx do
      {_draft, trial} = measured!(ctx, :contact, name: "other-rules")

      # The draft and "trial-rules" 1 declare "trial.identity" alike and "trial.contact"
      # differently; "other-rules" comes first by name, so its declaration would apply.
      assert [warning] = trial.warnings

      assert %{
               "kind" => "rule_declared_differently",
               "layer" => "global_mandatory",
               "term" => "trial.contact",
               "value" => "other-rules 2, trial-rules 1"
             } = warning

      assert Enum.map(warning["rule_sets"], & &1["name"]) == ["other-rules", "trial-rules"]

      stored = Ash.get!(RuleTrial, trial.id, ctx.opts)
      assert stored.warnings == trial.warnings

      # The compile refuses such a pair, so the trial measured nothing.
      assert trial.error =~ ~s(declare the rule "trial.contact" differently)
    end

    test "writes no finding, evaluation or revision", ctx do
      before = evaluations(ctx.org)
      {draft, _trial} = measured!(ctx, :both)
      assert length(evaluations(ctx.org)) == length(before)
      assert revision!(draft.id).status == :draft
    end

    test "an answer that does not come out again is unreproducible, not unchanged", ctx do
      unreproducible!(ctx)

      {_draft, trial} = measured!(ctx, :same)
      assert counts(trial) == expected(unchanged: 6, unreproducible: 1)

      assert [%{kind: :unreproducible, reason: "source_event_missing", before: nil, after: nil}] =
               flips(trial, ctx)

      # It is a flip like any other: somebody has to have seen it.
      assert error(put(trial, ctx)) =~ "1 flip(s) are not acknowledged"
    end

    test "a flip on a control that no rule is filed under has no severity, and is high", ctx do
      unreproducible!(ctx, %{control_id: "trial.gone"})
      {_draft, trial} = measured!(ctx, :same)
      assert [%{kind: :unreproducible, severity: nil, high_severity: true}] = flips(trial, ctx)
    end

    test "states the cap when it cuts the sample", ctx do
      draft = draft!("2", ctx.org, rules(:same))
      trial = Compliance.measure_rule_set!(draft.id, %{cap: 2}, ctx.opts)
      assert %{"taken" => 2, "cap" => 2, "truncated" => true} = sample(trial)
      assert error(Compliance.measure_rule_set(draft.id, %{cap: 2001}, ctx.opts)) =~ "cap"
    end

    test "evaluations another engine recorded are counted, not replayed", ctx do
      ComplianceEvaluation
      |> Ash.create!(
        %{
          organization_id: ctx.org,
          control_id: "other",
          subject_type: "user",
          subject_id: "1",
          bundle_hash: "another-engine",
          bundle_revision: "another-engine 1",
          evaluator: "other",
          compiler_version: "1",
          outcome: :compliant,
          fact_snapshot_hash: "x",
          evaluated_at: DateTime.utc_now()
        },
        authorize?: false
      )

      {_draft, trial} = measured!(ctx, :same)
      assert %{"taken" => 6, "outside" => 1} = sample(trial)
    end

    test "someone who may not read the events gets an errored report, not a clean one", ctx do
      grants = for right <- [:read, :create, :write], do: {RuleTrial, right, :global}
      reader = DailyFixtures.member!(ctx, "Measurer", grants)
      draft = draft!("2", ctx.org, rules(:same))

      trial =
        Compliance.measure_rule_set!(draft.id, %{}, actor: reader.actor, tenant: ctx.org)

      assert trial.error =~ "you may not read every source event"
      assert counts(trial) == expected([])
      assert sample(trial)["taken"] == 0
      refused_everywhere(trial, ctx, "the rule trial errored")
    end

    test "a draft that does not compile is an errored report", ctx do
      draft = draft!("2", ctx.org, rules(:same))
      Ash.Seed.update!(draft, %{rules_json: "{}"})
      trial = Compliance.measure_rule_set!(draft.id, %{}, ctx.opts)
      assert is_binary(trial.error)
      assert trial.effective_hash == nil
      refused_everywhere(trial, ctx, "the rule trial errored")
    end

    test "only a draft of the person's own organization", ctx do
      other = DailyFixtures.tenant!()
      theirs = draft!("2", other.tenant, rules(:same))
      shared = draft!("2", nil, rules(:same))

      for id <- [theirs.id, shared.id, Ash.UUID.generate()],
          do: assert(error(Compliance.measure_rule_set(id, %{}, ctx.opts)) =~ "does not exist")

      [active] =
        AshCompliance.Resources.RuleSetRevision
        |> Ash.Query.filter(organization_id == ^ctx.org and status == :active)
        |> Ash.read!(authorize?: false)

      assert error(Compliance.measure_rule_set(active.id, %{}, ctx.opts)) =~ "is active"
      assert Ash.read!(RuleTrial, ctx.opts) == []
    end
  end

  defp sample(trial), do: Map.new(trial.sample, fn {k, v} -> {to_string(k), v} end)

  describe "acknowledging" do
    test "records who and when, once", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)

      acknowledged = Compliance.acknowledge_flip!(flip.id, %{}, ctx.opts)
      assert acknowledged.acknowledged_by_id == ctx.user.id
      assert %DateTime{} = acknowledged.acknowledged_at

      assert [%{acknowledged: true, acknowledgement: %{acknowledged_by_id: by}} | _] =
               flips(trial, ctx)

      assert by == ctx.user.id

      assert error(Compliance.acknowledge_flip(flip.id, %{}, ctx.opts)) =~
               "already acknowledged"
    end

    test "nobody can name the person or the moment", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)

      for input <- [
            %{acknowledged_by_id: Ash.UUID.generate()},
            %{acknowledged_at: DateTime.utc_now()}
          ],
          do:
            assert(
              error(Compliance.acknowledge_flip(flip.id, input, ctx.opts)) =~ "No such input"
            )
    end

    test "a batch records all", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      ids = Enum.map(flips(trial, ctx), & &1.id)

      assert Compliance.acknowledge_flips!(ids, ctx.opts) == 3
      assert Enum.all?(flips(trial, ctx), & &1.acknowledged)
    end

    test "a batch with one of high severity records none", ctx do
      {_draft, trial} = measured!(ctx, :both)
      ids = trial |> flips(ctx) |> Enum.map(& &1.id)

      assert error(Compliance.acknowledge_flips(ids, ctx.opts)) =~ "on its own, not in a batch"
      refute Enum.any?(flips(trial, ctx), & &1.acknowledged)
    end

    test "a batch of one is a batch, and so is a bulk create by code", ctx do
      {_draft, trial} = measured!(ctx, :identity)
      [flip | _] = flips(trial, ctx)
      assert flip.high_severity

      assert error(Compliance.acknowledge_flips([flip.id], ctx.opts)) =~ "on its own"

      assert %{status: :error, errors: [error]} =
               Ash.bulk_create(
                 [%{rule_trial_flip_id: flip.id}],
                 RuleTrialAcknowledgement,
                 :acknowledge,
                 ctx.opts ++ [return_errors?: true]
               )

      assert Exception.message(error) =~ "on its own"
      assert Compliance.acknowledge_flip!(flip.id, %{}, ctx.opts)
    end

    test "a flip with no declared severity is refused in a batch", ctx do
      unreproducible!(ctx, %{control_id: "trial.gone"})
      {_draft, trial} = measured!(ctx, :same)
      [flip] = flips(trial, ctx)
      assert error(Compliance.acknowledge_flips([flip.id], ctx.opts)) =~ "on its own"
    end

    test "a batch is of one report, and of flips that exist", ctx do
      {_draft, one} = measured!(ctx, :contact)
      {_draft, two} = measured!(ctx, :extra, name: "trial-others")
      [a, b] = for trial <- [one, two], do: hd(flips(trial, ctx)).id

      assert error(Compliance.acknowledge_flips([a, b], ctx.opts)) =~ "2 rule trials"

      assert error(Compliance.acknowledge_flips([a, Ash.UUID.generate()], ctx.opts)) =~
               "does not exist"

      refute hd(flips(one, ctx)).acknowledged
    end

    test "is a person's act", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)

      for actor <- [SystemActor.oban(), nil] do
        opts = [actor: actor, tenant: ctx.org]
        assert {:error, _} = Compliance.acknowledge_flip(flip.id, %{}, opts)
        assert {:error, _} = Compliance.acknowledge_flips([flip.id], opts)
        assert {:error, _} = Compliance.put_rule_set_into_force(trial, opts)
        assert {:error, _} = Compliance.measure_rule_set(trial.rule_set_revision_id, %{}, opts)
      end
    end

    test "a person's authority inside an agent's work is not the person", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)
      opts = ctx.opts ++ [context: %{ash_agent: %{run_id: Ash.UUID.generate()}}]

      for result <- [
            Compliance.acknowledge_flip(flip.id, %{}, opts),
            Compliance.acknowledge_flips([flip.id], opts),
            Compliance.measure_rule_set(trial.rule_set_revision_id, %{}, opts)
          ],
          do: assert(error(result) =~ "only a person acting as themselves")

      acknowledge_all!(trial, ctx)

      assert error(Compliance.put_rule_set_into_force(trial, opts)) =~
               "only a person acting as themselves"

      assert length(Compliance.rule_trials_for_revision!(trial.rule_set_revision_id, ctx.opts)) ==
               1
    end

    test "someone who may only read cannot acknowledge, one by one or in a batch", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)

      grants =
        for resource <- [RuleTrial, RuleTrialFlip, RuleTrialAcknowledgement],
            do: {resource, :read, :global}

      reader = DailyFixtures.member!(ctx, "Reader", grants)
      opts = [actor: reader.actor, tenant: ctx.org]

      assert length(flips(trial, %{opts: opts})) == 3
      assert {:error, %Ash.Error.Forbidden{}} = Compliance.acknowledge_flip(flip.id, %{}, opts)
      assert {:error, _} = Compliance.acknowledge_flips([flip.id], opts)
      assert {:error, %Ash.Error.Forbidden{}} = put(trial, %{opts: opts})
      refute hd(flips(trial, ctx)).acknowledged
    end

    test "nobody acknowledges a flip they may not read", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)
      grants = for right <- [:read, :create], do: {RuleTrialAcknowledgement, right, :global}
      blind = DailyFixtures.member!(ctx, "Blind", grants)
      opts = [actor: blind.actor, tenant: ctx.org]

      assert error(Compliance.acknowledge_flip(flip.id, %{}, opts)) =~ "does not exist"
      refute hd(flips(trial, ctx)).acknowledged
    end

    test "another organization's person sees and acknowledges nothing", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      [flip | _] = flips(trial, ctx)
      other = DailyFixtures.tenant!()

      for tenant <- [other.tenant, ctx.org] do
        opts = [actor: other.actor, tenant: tenant]
        assert Ash.read!(RuleTrial, opts) == []
        assert Ash.read!(RuleTrialFlip, opts) == []
        assert {:error, _} = Compliance.acknowledge_flip(flip.id, %{}, opts)
        assert {:error, _} = Compliance.put_rule_set_into_force(trial, opts)
      end

      refute hd(flips(trial, ctx)).acknowledged
    end

    test "nobody writes a flip", ctx do
      {_draft, trial} = measured!(ctx, :contact)

      assert {:error, %Ash.Error.Forbidden{}} =
               RuleTrialFlip
               |> Ash.Changeset.for_create(
                 :record,
                 %{
                   rule_trial_id: trial.id,
                   position: 99,
                   kind: :pass_to_fail,
                   evaluation_ids: []
                 },
                 ctx.opts
               )
               |> Ash.create()
    end
  end

  describe "putting into force" do
    test "says how many flips are missing until none is", ctx do
      {draft, trial} = measured!(ctx, :both)
      flips = flips(trial, ctx)

      for {flip, left} <- Enum.with_index(flips, &{&1, length(flips) - &2}) do
        assert error(put(trial, ctx)) =~ "#{left} flip(s) are not acknowledged"
        assert refusal(trial, ctx) =~ "#{left} flip(s)"
        assert revision!(draft.id).status == :draft
        Compliance.acknowledge_flip!(flip.id, %{}, ctx.opts)
      end

      [former] = active_bundles(ctx.org)
      assert refusal(trial, ctx) == nil
      assert {:ok, done} = put(trial, ctx)

      assert done.put_into_force_by_id == ctx.user.id
      assert %DateTime{} = done.put_into_force_at
      assert revision!(draft.id).status == :active

      assert [bundle] = active_bundles(ctx.org)
      assert bundle.id == done.policy_bundle_id
      assert bundle.id != former.id
      {:ok, decoded} = AshRules.Ir.decode(bundle.rules_json)
      assert AshCompliance.RuleSet.Trial.rules_hash(decoded) == trial.effective_hash

      # The next event is answered by the rules that were measured.
      review!(ctx, 4, [["identity_confirmed", true], ["email_domain", "example.com"]])

      assert Enum.find(
               evaluations(ctx.org),
               &(&1.subject_id == "4" and &1.control_id == "trial.contact")
             ).outcome == :noncompliant
    end

    test "counts what is left for a page", ctx do
      {_draft, trial} = measured!(ctx, :both)
      load = [:flip_count, :unacknowledged_count, :unacknowledged_high_count]

      assert %{flip_count: 5, unacknowledged_count: 5, unacknowledged_high_count: 2} =
               Ash.load!(trial, load, ctx.opts)

      high = Enum.find(flips(trial, ctx), & &1.high_severity)
      Compliance.acknowledge_flip!(high.id, %{}, ctx.opts)

      assert %{flip_count: 5, unacknowledged_count: 4, unacknowledged_high_count: 1} =
               Ash.load!(trial, load, ctx.opts)
    end

    test "happens once", ctx do
      {_draft, trial} = measured!(ctx, :same)
      assert {:ok, done} = put(trial, ctx)
      assert error(put(trial, ctx)) =~ "the revision is active"
      assert error(put(done, ctx)) =~ "the revision is active"
    end

    test "a draft that refuses the recorded facts cannot be acknowledged into force", ctx do
      {_draft, trial} = measured!(ctx, :refuses)
      assert counts(trial)["failed"] > 0
      refused_everywhere(trial, ctx, "the draft could not answer")
    end

    test "a new measurement inherits no acknowledgement and replaces the old report", ctx do
      {draft, first} = measured!(ctx, :contact)
      acknowledge_all!(first, ctx)
      assert refusal(first, ctx) == nil

      second = Compliance.measure_rule_set!(draft.id, %{}, ctx.opts)
      assert error(put(second, ctx)) =~ "3 flip(s) are not acknowledged"
      refused_everywhere(first, ctx, "the draft was measured again since")

      assert [%{id: newest}, %{id: oldest}] =
               Compliance.rule_trials_for_revision!(draft.id, ctx.opts)

      assert {newest, oldest} == {second.id, first.id}
    end

    test "a draft whose rules changed is stale", ctx do
      {draft, trial} = measured!(ctx, :contact)
      changed = rules(:both)

      Ash.Seed.update!(draft, %{
        rules_json: AshRules.Ir.encode!(changed),
        content_hash: changed.content_hash
      })

      refused_everywhere(trial, ctx, "no longer the ones this trial measured")
    end

    test "a draft whose rules changed under its old hash is stale too", ctx do
      {draft, trial} = measured!(ctx, :contact)
      Ash.Seed.update!(draft, %{rules_json: AshRules.Ir.encode!(rules(:both))})
      refused_everywhere(trial, ctx, "no longer the ones this trial measured")
    end

    test "a draft that no longer decodes is stale", ctx do
      {draft, trial} = measured!(ctx, :contact)
      Ash.Seed.update!(draft, %{rules_json: "{}"})
      refused_everywhere(trial, ctx, "no longer the ones this trial measured")
    end

    test "a waiver approved since makes it stale", ctx do
      {_draft, trial} = measured!(ctx, :contact)
      now = DateTime.utc_now()

      Ash.create!(
        PolicyOverride,
        %{
          organization_id: ctx.org,
          kind: :waive,
          rule_id: "trial.identity",
          reason: "SYNTHETIC",
          requested_by: "someone",
          approver: "another",
          approved_at: now,
          starts_at: DateTime.truncate(now, :second),
          expires_at: DateTime.add(now, 86_400),
          compensating_controls: ["none"]
        },
        authorize?: false
      )

      refused_everywhere(trial, ctx, "no longer the ones this trial measured")
    end

    test "another rule set put into force since makes it stale", ctx do
      {_draft, trial} = measured!(ctx, :contact)

      {_other, measured} = measured!(ctx, :extra, name: "trial-others", revision: "1")
      acknowledge_all!(measured, ctx)
      assert {:ok, _} = put(measured, ctx)

      refused_everywhere(trial, ctx, "no longer the ones this trial measured")
    end

    test "another rule set that goes into force during the act is seen, and nothing moves", ctx do
      {draft, trial} = measured!(ctx, :same)
      other = draft!("1", ctx.org, rules(:extra), name: "trial-others")
      [former] = active_bundles(ctx.org)
      test = self()
      event = [:ash, Ash.Domain.Info.short_name(AshCompliance.Domain), :update, :stop]

      # Other code's direct activation, after the report was checked and before the bundle is
      # compiled.
      :telemetry.attach(
        {__MODULE__, test},
        event,
        fn _event, _measurements, %{action: action}, _config ->
          if self() == test and action == :validate do
            :telemetry.detach({__MODULE__, test})

            activate!(other)
          end
        end,
        nil
      )

      assert error(put(trial, ctx)) =~ "no longer the ones this trial measured"
      assert revision!(draft.id).status == :draft
      assert Enum.map(active_bundles(ctx.org), & &1.id) == [former.id]
    end

    test "a report that does not count every kind is refused", ctx do
      {_draft, trial} = measured!(ctx, :contact)

      for counts <- [
            %{},
            Map.delete(counts(trial), "failed"),
            Map.put(counts(trial), "failed", nil),
            Map.put(counts(trial), "unreproducible", "0"),
            Map.put(counts(trial), "failed", -1)
          ] do
        trial = Ash.Seed.update!(trial, %{counts: counts})
        refused_everywhere(trial, ctx, "the rule trial is incomplete")
      end
    end

    test "a report that lost a flip, or whose flip was regraded, is refused", ctx do
      {_draft, trial} = measured!(ctx, :identity)
      acknowledge_all!(trial, ctx)
      assert refusal(trial, ctx) == nil
      [flip, other] = flips(trial, ctx)

      Ash.Seed.update!(flip, %{severity: :low})
      refused_everywhere(trial, ctx, "the rule trial is incomplete")

      Ash.Seed.update!(flip, %{severity: :high})
      AshEnterprise.Repo.delete!(other)
      refused_everywhere(trial, ctx, "the rule trial is incomplete")
    end

    test "the report is the one on record, not the one the caller holds", ctx do
      draft = draft!("2", ctx.org, rules(:same))
      Ash.Seed.update!(draft, %{rules_json: "{}"})
      errored = Compliance.measure_rule_set!(draft.id, %{}, ctx.opts)
      assert error(put(%{errored | error: nil}, ctx)) =~ "the rule trial errored"
    end

    test "a missing report is refused" do
      assert {:error, :missing} = RuleTrial.Gate.check(nil)
      assert RuleTrial.Gate.message(:missing) =~ "no rule trial"
    end

    test "evaluations recorded since do not make it stale", ctx do
      {_draft, trial} = measured!(ctx, :same)
      review!(ctx, 5, [["email_domain", "example.com"]])
      assert {:ok, _} = put(trial, ctx)
    end

    test "the package's own activation asks for no trial", ctx do
      draft = draft!("2", ctx.org, rules(:both))

      draft
      |> AshCompliance.Domain.validate_rule_set_revision!(ctx.opts)
      |> AshCompliance.Domain.approve_rule_set_revision!(ctx.opts)
      |> AshCompliance.Domain.activate_rule_set_revision!(ctx.opts)

      assert revision!(draft.id).status == :active
    end
  end

  test "a seed run again leaves the revision a person put into force" do
    org = DailyFixtures.tenant!()
    {:ok, _bundle} = Compliance.Seeds.seed(org.tenant)
    ctx = Map.merge(org, %{org: org.tenant, opts: [actor: org.actor, tenant: org.tenant]})

    [draft] =
      AshCompliance.Resources.RuleSetRevision
      |> Ash.Query.filter(organization_id == ^org.tenant and status == :draft)
      |> Ash.read!(authorize?: false)

    trial = Compliance.measure_rule_set!(draft.id, %{}, ctx.opts)
    assert trial.error == nil
    assert {:ok, %{policy_bundle_id: bundle_id}} = put(trial, ctx)

    assert {:ok, %{id: ^bundle_id}} = Compliance.Seeds.seed(org.tenant)
    assert revision!(draft.id).status == :active
  end

  test "the events are read as the person measuring", ctx do
    assert Ash.count!(EventLog, ctx.opts) == 6
  end
end
