defmodule AshEnterprise.Induction.GateSpace do
  @moduledoc """
  The gate-question Space (the synthesis plan's S3, second half): search
  over the pre-flight gate's decision table, with the gate's own checker
  as the fence — not `AshDecisions.Induction.Space`'s byte-fidelity round trip.

  It differs from the decision-table Space only in its evaluation: a
  multi-output table (decision, rule, reason) is scored on its `decision`
  by `AshDecisions.Induction.Scorer`, so `evaluate/3` projects that key. Everything else —
  the byte-fidelity `valid?/2` fence, the canonical key, the complexity —
  is `AshDecisions.Induction.Space`'s, because the mining models are description-stripped
  (`GateOutcomes.mining_xml/1`) and round-trip cleanly. The loader's
  fidelity gap and its host interim are recorded in `docs/BLEEDING-EDGE.md`
  §3; the checker that governs the landed file is still the gate's own
  (`AshAgentTools.Gate.verify/1`), run by the person's landing PR, and the
  propose-time loader fence (`GateProposal.Changes.CompileTable`) stays.

  Evaluation is the same engine the production gate runs (`Boxic.DMN.
  evaluate/3`), the candidate is data, and a multi-output table (decision,
  rule, reason) is scored on its `decision` by `AshDecisions.Induction.Scorer`.
  """

  @behaviour AshInduction.Space

  alias AshDecisions.Induction.Space
  alias Boxic.DMN

  @decision "Gate"

  @impl true
  def root(%{model: model}), do: model

  @impl true
  def canonical_key(model), do: Space.canonical_key(model)

  # The mining models are description-stripped (`GateOutcomes.mining_xml/1`),
  # so the loader's fidelity losses are gone and the full byte-fidelity
  # fence applies again: a candidate must round-trip without loss to be
  # worth an evaluation. What remains fenced at landing is the gate's own
  # verifier (`AshAgentTools.Gate.verify/1` — the `ash_decisions` compiler
  # and publish-time verifier), which the person's landing PR runs.
  @impl true
  def valid?(model, _context) when is_map(model) do
    Space.valid?(model, %{decision: @decision})
  end

  def valid?(_model, _context), do: false

  @impl true
  def evaluate(model, %{inputs: inputs}, _context) do
    case DMN.evaluate(model, @decision, inputs) do
      {:ok, %{"decision" => decision}} -> {:ok, decision}
      {:ok, decision} when is_binary(decision) -> {:ok, decision}
      {:ok, other} -> {:error, {:no_decision, other}}
      {:error, reason} -> {:error, reason}
    end
  end

  def evaluate(_model, _case, _context), do: {:error, :no_inputs}

  @impl true
  def complexity(model, _context), do: Space.complexity(model, %{decision: @decision})
end
