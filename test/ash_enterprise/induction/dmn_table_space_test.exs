defmodule AshDecisions.Induction.SpaceTest do
  @moduledoc """
  S2 (the synthesis plan): the decision-table Space searches the closed DMN
  IR itself. The fixture plants a FIRST-hit band table, breaks two of its
  outputs and drops a rule, then hands the broken model to `AshInduction.
  Search` with the guarded-edit proposers. Pass bar: the search recovers the
  planted answers exactly (0 error), deterministically, and the winner
  encodes to DMN XML the package's own loader accepts.
  """

  use ExUnit.Case, async: true

  alias AshDecisions.Induction.Proposers
  alias AshDecisions.Induction.Scorer
  alias AshDecisions.Induction.Space
  alias AshInduction.{Posterior, Search}

  @decision "band"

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
        <rule id="r2"><inputEntry><text>&gt; 100000</text></inputEntry><inputEntry><text>-</text></inputEntry><outputEntry><text>"review"</text></outputEntry></rule>
        <rule id="r3"><inputEntry><text>-</text></inputEntry><inputEntry><text>-</text></inputEntry><outputEntry><text>"omit"</text></outputEntry></rule>
      </decisionTable>
    </decision>
  </definitions>
  """

  # The broken baseline: r1 answers "review" (one output flip), r2 is gone
  # (one rule drop). Two kinds of damage, one proposer family to repair.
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

  defp planted_model do
    {:ok, model} = Boxic.DMN.load_xml(@planted_xml)
    model
  end

  defp broken_model do
    {:ok, model} = Boxic.DMN.load_xml(@broken_xml)
    model
  end

  defp dec_inputs(income, risk), do: %{"income" => Decimal.new(income), "risk" => risk}

  defp input_grid do
    [
      dec_inputs("150000", "high"),
      dec_inputs("150000", "low"),
      dec_inputs("50000", "high"),
      dec_inputs("50000", "low"),
      dec_inputs("200000", "medium"),
      dec_inputs("10000", "medium")
    ]
  end

  # Cases drawn from the PLANTED table — the "steward answers" the search
  # must satisfy, including the two the broken model gets wrong.
  defp cases do
    Enum.map(input_grid(), fn inputs ->
      {:ok, expected} = Boxic.DMN.evaluate(planted_model(), @decision, inputs)
      %{inputs: inputs, expected: expected}
    end)
  end

  defp total_error(model, cases) do
    Enum.map(cases, fn c ->
      case AshDecisions.Induction.Space.evaluate(model, c, %{decision: @decision}) do
        {:ok, prediction} -> Scorer.score_case(prediction, c, %{decision: @decision})
        {:error, _} -> 1.0
      end
    end)
    |> Enum.sum()
  end

  defp search(broken, cases, opts) do
    context =
      Map.merge(
        %{
          model: broken,
          decision: @decision,
          allowed_values: %{output: ["admit", "review", "omit"]},
          proposals_per_generation: 16,
          baseline_rule_count: AshDecisions.Induction.Space.rule_count(broken, @decision)
        },
        opts[:extra_context] || %{}
      )

    Search.run(
      AshDecisions.Induction.Space,
      [AshDecisions.Induction.Proposers],
      AshDecisions.Induction.Scorer,
      cases,
      context: context,
      max_generations: opts[:generations] || 60,
      max_evaluations: opts[:evaluations] || 16_000,
      # The chained fix needs several non-improving generations to assemble;
      # two plateau rounds would starve most seed trajectories (and the
      # trajectory itself is seed-derivation-sensitive across OTP builds,
      # since proposer seeds hash through phash2). The budget is data.
      early_stop_rounds: 25,
      seed: opts[:seed] || 7
    )
  end

  test "the space evaluates through the package's own interpreter" do
    planted = planted_model()

    assert {:ok, "admit"} =
             AshDecisions.Induction.Space.evaluate(
               planted,
               %{inputs: dec_inputs("150000", "high")},
               %{
                 decision: @decision
               }
             )

    assert {:ok, "omit"} =
             AshDecisions.Induction.Space.evaluate(
               planted,
               %{inputs: dec_inputs("10000", "high")},
               %{
                 decision: @decision
               }
             )
  end

  test "the search recovers the planted answers from the broken table" do
    broken = broken_model()
    cases = cases()

    # The baseline genuinely misses damaged cases.
    assert total_error(broken, cases) > 0.0

    {:ok, result} = search(broken, cases, seed: 7)
    best = hd(result.candidates)

    # The promise is zero ERROR; the total still carries the complexity of
    # the added rules (the objective's compression term), so it never is 0.
    assert best.error_score == 0.0
    assert best.total_score > 0.0
    assert AshDecisions.Induction.Space.valid?(best.candidate, %{decision: @decision})
    assert total_error(best.candidate, cases) == 0.0
  end

  test "the winner encodes to DMN XML the package itself accepts" do
    broken = broken_model()
    {:ok, result} = search(broken, cases(), seed: 7)
    best = hd(result.candidates).candidate

    assert {:ok, xml} = Boxic.DMN.encode_xml(best)
    assert {:ok, reloaded} = Boxic.DMN.load_xml(xml)
    assert {:ok, "admit"} = Boxic.DMN.evaluate(reloaded, @decision, dec_inputs("150000", "high"))
  end

  test "search is deterministic under a fixed seed" do
    broken = broken_model()

    {:ok, first} = search(broken, cases(), seed: 11)
    {:ok, second} = search(broken, cases(), seed: 11)

    keys = fn result ->
      Enum.map(result.candidates, &AshDecisions.Induction.Space.canonical_key(&1.candidate))
    end

    assert keys.(first) == keys.(second)
    assert first.evaluations == second.evaluations
  end

  test "an invalid candidate is refused, not scored" do
    planted = planted_model()

    # A context naming a decision that does not exist makes every candidate
    # invalid; the search must refuse them all and spend no evaluations.
    {:ok, result} =
      Search.run(
        AshDecisions.Induction.Space,
        [AshDecisions.Induction.Proposers],
        AshDecisions.Induction.Scorer,
        cases(),
        context: %{model: planted, decision: "no_such_decision"},
        max_generations: 2,
        seed: 3
      )

    assert result.evaluations == 0
    assert result.invalid > 0
  end

  test "the posterior keeps an out-of-model share and stays uncalibrated" do
    broken = broken_model()
    {:ok, result} = search(broken, cases(), seed: 7)

    scored =
      Enum.map(result.candidates, fn cr ->
        %{score: cr.total_score, candidate: cr.candidate, key: cr.key}
      end)

    posterior = Posterior.compute(scored, dummy_score: 3.0)
    assert posterior.calibrated? == false
    assert posterior.unknown_share > 0.0
  end
end
