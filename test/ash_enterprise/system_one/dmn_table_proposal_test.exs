defmodule AshEnterprise.SystemOne.DmnTableProposalTest do
  @moduledoc """
  The artifact gate (synthesis plan Phase 2; ADR 0096, ADR 0079): a search
  winner is filed as a proposal carrying its exact XML and lineage; an
  artifact that does not render is refused at propose time; activation is a
  person's act that saves the key's draft definition and stamps the person;
  a second proposal cannot activate over an unpublished draft; rejection
  records the person and saves nothing. One test runs the whole gate end to
  end from a real search over the S2 decision-table space.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  require Ash.Query

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshDecisions.Induction.Proposers
  alias AshDecisions.Induction.Scorer
  alias AshDecisions.Induction.Space
  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Induction.Artifact
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.DmnTableProposal
  alias AshInduction.Search

  @decision "band"

  # The reference table the cases are drawn from (r1 admits high income, r3
  # omits everything else).
  @planted_xml """
  <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
  <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/" namespace="https://example.test/banding" name="banding" id="d-banding">
    <inputData name="income" id="in-income"><variable typeRef="number" name="income"/></inputData>
    <inputData name="risk" id="in-risk"><variable typeRef="string" name="risk"/></inputData>
    <decision name="band" id="d-band">
      <variable typeRef="string" name="band"/>
      <informationRequirement><requiredInput href="#in-income"/></informationRequirement>
      <informationRequirement><requiredInput href="#in-risk"/></informationRequirement>
      <decisionTable hitPolicy="FIRST" outputLabel="band">
        <input id="i-income" label="income"><inputExpression typeRef="number"><text>income</text></inputExpression></input>
        <input id="i-risk" label="risk"><inputExpression typeRef="string"><text>risk</text></inputExpression></input>
        <output id="o-band" name="band" typeRef="string"/>
        <rule id="r1"><inputEntry><text>&gt; 100000</text></inputEntry><inputEntry><text>"high"</text></inputEntry><outputEntry><text>"admit"</text></outputEntry></rule>
        <rule id="r3"><inputEntry><text>-</text></inputEntry><inputEntry><text>-</text></inputEntry><outputEntry><text>"omit"</text></outputEntry></rule>
      </decisionTable>
    </decision>
  </definitions>
  """

  # The broken baseline: r1 answers "review" (one output flip). A real
  # search over the guarded-edit proposers repairs it.
  @broken_xml """
  <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
  <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/" namespace="https://example.test/banding" name="banding" id="d-banding">
    <inputData name="income" id="in-income"><variable typeRef="number" name="income"/></inputData>
    <inputData name="risk" id="in-risk"><variable typeRef="string" name="risk"/></inputData>
    <decision name="band" id="d-band">
      <variable typeRef="string" name="band"/>
      <informationRequirement><requiredInput href="#in-income"/></informationRequirement>
      <informationRequirement><requiredInput href="#in-risk"/></informationRequirement>
      <decisionTable hitPolicy="FIRST" outputLabel="band">
        <input id="i-income" label="income"><inputExpression typeRef="number"><text>income</text></inputExpression></input>
        <input id="i-risk" label="risk"><inputExpression typeRef="string"><text>risk</text></inputExpression></input>
        <output id="o-band" name="band" typeRef="string"/>
        <rule id="r1"><inputEntry><text>&gt; 100000</text></inputEntry><inputEntry><text>"high"</text></inputEntry><outputEntry><text>"review"</text></outputEntry></rule>
        <rule id="r3"><inputEntry><text>-</text></inputEntry><inputEntry><text>-</text></inputEntry><outputEntry><text>"omit"</text></outputEntry></rule>
      </decisionTable>
    </decision>
  </definitions>
  """

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  defp dec_inputs(income, risk), do: %{"income" => Decimal.new(income), "risk" => risk}

  defp cases_over(model, inputs_list) do
    Enum.map(inputs_list, fn inputs ->
      {:ok, expected} = Boxic.DMN.evaluate(model, @decision, inputs)
      %{inputs: inputs, expected: expected}
    end)
  end

  # A small, fast search whose winner is the planted table itself: the root
  # already answers every case, so one generation suffices.
  defp quick_search_result do
    {:ok, model} = Boxic.DMN.load_xml(@planted_xml)

    cases = cases_over(model, [dec_inputs("150000", "high"), dec_inputs("10000", "low")])

    context = %{
      model: model,
      decision: @decision,
      allowed_values: %{output: ["admit", "review", "omit"]},
      proposals_per_generation: 4,
      baseline_rule_count: AshDecisions.Induction.Space.rule_count(model, @decision)
    }

    {:ok, result} =
      Search.run(
        AshDecisions.Induction.Space,
        [AshDecisions.Induction.Proposers],
        AshDecisions.Induction.Scorer,
        cases,
        context: context,
        max_generations: 1,
        max_evaluations: 50,
        seed: 5
      )

    {:ok, result, cases}
  end

  defp propose!(tenant, admin, result, cases, extra \\ []) do
    Artifact.propose_from_search(
      {:ok, result},
      [
        decision_key: "induction_band",
        name: "Induced band table",
        tenant: tenant,
        actor: admin.actor,
        cases: cases
      ] ++ extra
    )
  end

  defp propose_raw!(tenant, attrs) do
    defaults = %{
      proposer: "test",
      search_seed: 1,
      scores: %{},
      search_stats: %{},
      cases_digest: "sha256:00"
    }

    Ash.create(
      Ash.Changeset.for_create(DmnTableProposal, :propose, Map.merge(defaults, attrs)),
      tenant: tenant,
      authorize?: false
    )
  end

  test "propose remembers the artifact with its derived hash and full lineage", %{
    tenant: tenant,
    admin: admin
  } do
    {:ok, result, cases} = quick_search_result()

    assert {:ok, proposal} = propose!(tenant, admin, result, cases)
    assert proposal.status == :proposed
    assert proposal.decision_key == "induction_band"
    assert proposal.name == "Induced band table"
    assert proposal.search_seed == 5
    assert proposal.proposer =~ "AshInduction.Search"

    assert proposal.content_hash ==
             Base.encode16(:crypto.hash(:sha256, proposal.xml), case: :lower)

    assert proposal.cases_digest == Artifact.cases_digest(cases)
    assert proposal.content_hash != proposal.cases_digest

    assert %{"evaluations" => n, "stop_reason" => reason} = proposal.search_stats
    assert is_integer(n) and n >= 1
    assert is_binary(reason)

    assert %{"error" => 0.0, "total" => total} = proposal.scores
    assert total > 0.0

    assert {:ok, reloaded} = Boxic.DMN.load_xml(proposal.xml)
    assert {:ok, "admit"} = Boxic.DMN.evaluate(reloaded, @decision, dec_inputs("150000", "high"))
  end

  test "propose refuses XML that does not render", %{tenant: tenant} do
    assert {:error, changeset} =
             propose_raw!(tenant, %{
               decision_key: "broken",
               name: "Broken",
               xml: "not a DMN document at all"
             })

    assert changeset.errors != []
  end

  test "propose refuses a search result with no candidates", %{tenant: tenant} do
    assert {:error, :no_candidates} =
             Artifact.propose_from_search({:ok, %{candidates: [], seed: 1}},
               decision_key: "k",
               tenant: tenant,
               cases: [%{}]
             )

    assert {:error, :anything} =
             Artifact.propose_from_search({:error, :anything}, decision_key: "k", tenant: tenant)
  end

  test "propose fills the baseline hash from the key's latest definition", %{
    tenant: tenant,
    admin: admin
  } do
    {:ok, result, cases} = quick_search_result()

    assert {:ok, fresh} = propose!(tenant, admin, result, cases)
    assert fresh.baseline_content_hash == nil

    {:ok, _} =
      fresh
      |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, actor: admin.actor)
      |> Ash.update()

    assert {:ok, second} = propose!(tenant, admin, result, cases)
    assert second.baseline_content_hash == fresh.content_hash
  end

  test "activation is a person's act that saves the draft definition and stamps them", %{
    tenant: tenant,
    admin: admin
  } do
    {:ok, result, cases} = quick_search_result()
    {:ok, proposal} = propose!(tenant, admin, result, cases)

    assert {:error, %Ash.Error.Forbidden{}} =
             proposal
             |> Ash.Changeset.for_update(:activate, %{},
               tenant: tenant,
               actor: SystemActor.process()
             )
             |> Ash.update()

    assert {:ok, activated} =
             proposal
             |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert activated.status == :activated
    assert activated.activated_by =~ "@"

    assert {:ok, draft} =
             Definition
             |> Ash.Query.filter(key == "induction_band" and status == :draft)
             |> Ash.read_one(tenant: tenant, authorize?: false)

    assert draft.content_hash == activated.content_hash
    assert draft.xml == activated.xml
  end

  test "a second proposal cannot activate over an unpublished draft", %{
    tenant: tenant,
    admin: admin
  } do
    {:ok, result, cases} = quick_search_result()
    {:ok, first} = propose!(tenant, admin, result, cases)

    {:ok, _} =
      first
      |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, actor: admin.actor)
      |> Ash.update()

    {:ok, second} = propose!(tenant, admin, result, cases, name: "Second")

    assert {:error, %Ash.Error.Invalid{}} =
             second
             |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert second.status == :proposed
  end

  test "reject records the person and saves nothing", %{tenant: tenant, admin: admin} do
    {:ok, result, cases} = quick_search_result()
    {:ok, proposal} = propose!(tenant, admin, result, cases)

    assert {:ok, rejected} =
             proposal
             |> Ash.Changeset.for_update(:reject, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert rejected.status == :rejected
    assert rejected.rejected_by =~ "@"

    assert {:ok, nil} =
             Definition
             |> Ash.Query.filter(key == "induction_band")
             |> Ash.read_one(tenant: tenant, authorize?: false)
  end

  test "the whole gate end to end: a search winner repairs a broken table and lands as a draft",
       %{
         tenant: tenant,
         admin: admin
       } do
    {:ok, broken} = Boxic.DMN.load_xml(@broken_xml)
    {:ok, planted} = Boxic.DMN.load_xml(@planted_xml)

    cases =
      cases_over(planted, [
        dec_inputs("150000", "high"),
        dec_inputs("150000", "low"),
        dec_inputs("10000", "medium")
      ])

    context = %{
      model: broken,
      decision: @decision,
      allowed_values: %{output: ["admit", "review", "omit"]},
      proposals_per_generation: 8,
      baseline_rule_count: AshDecisions.Induction.Space.rule_count(broken, @decision)
    }

    # early_stop_rounds widened: the chained fix needs several
    # non-improving generations to assemble (see dmn_table_space_test).
    {:ok, result} =
      Search.run(
        AshDecisions.Induction.Space,
        [AshDecisions.Induction.Proposers],
        AshDecisions.Induction.Scorer,
        cases,
        context: context,
        max_generations: 60,
        max_evaluations: 4_000,
        early_stop_rounds: 25,
        seed: 7
      )

    best = hd(result.candidates)
    assert best.error_score == 0.0

    assert {:ok, proposal} =
             Artifact.propose_from_search(
               {:ok, result},
               decision_key: "induction_band",
               tenant: tenant,
               actor: admin.actor,
               cases: cases,
               posterior_unknown_share: 0.25
             )

    assert {:ok, activated} =
             proposal
             |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, actor: admin.actor)
             |> Ash.update()

    assert activated.activated_by =~ "@"

    assert {:ok, draft} =
             Definition
             |> Ash.Query.filter(key == "induction_band" and status == :draft)
             |> Ash.read_one(tenant: tenant, authorize?: false)

    {:ok, winner} = Boxic.DMN.load_xml(draft.xml)

    assert {:ok, "admit"} = Boxic.DMN.evaluate(winner, @decision, dec_inputs("150000", "high"))
  end
end
