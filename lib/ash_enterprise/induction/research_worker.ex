defmodule AshEnterprise.Induction.ResearchWorker do
  @moduledoc """
  The durable research job (the synthesis plan's S4 harness): one job per
  walk, one queue, retry on top of the checkpoint. A kill costs at most the
  generation that was mid-flight — the retry finds the walk's checkpoint
  row (`AshEnterprise.SystemOne.InductionCheckpoint`) and resumes it
  bit-for-bit, which is the harness's pass bar, not an aspiration.

  The args name the space and its problem; the corpus comes from the
  recorded outcomes (`AshEnterprise.Induction.LawOutcomes`), never the
  live tree — the phase's kill criterion. A job whose space is unknown
  fails honestly (`{:error, :unknown_space}`), and Oban's retry sees the
  same refusal, not a crash loop.

  Completion announces `run_completed` (the checkpoint's `:save` emits it);
  the proposal a completed walk feeds is filed through the ordinary ADR 0079
  machinery by the caller that reads the result, never by this job.
  """

  # `unique` on the walk's identity: the same run_ref must not race itself.
  # Retries are replay-safe by construction — a retry finds the checkpoint
  # and resumes it bit-for-bit, costing at most the generation mid-flight.
  use Oban.Worker,
    queue: :induction,
    max_attempts: 3,
    unique: [
      period: 3_600,
      states: [:available, :scheduled, :executing, :retryable],
      keys: [:space, :run_ref]
    ]

  require Logger

  alias AshAgentTools.Laws.Induction
  alias AshEnterprise.Induction.{GateOutcomes, GateSnapshot, GateSpace, LawOutcomes, Research}

  @impl true
  def perform(%Oban.Job{args: args}) do
    with {:ok, plan} <- plan(args["space"], args),
         opts =
           [
             space: args["space"],
             run_ref: args["run_ref"],
             seed: args["seed"],
             max_generations: args["max_generations"],
             cases_digest: plan.digest,
             tenant: args["tenant"],
             context: plan.context
           ] ++ snapshot_opts(args["space"]),
         {:ok, result} <-
           Research.run!(plan.space, plan.proposers, plan.scorer, plan.cases, opts) do
      Logger.info("research walk #{args["run_ref"]} finished: #{result.stop_reason}")
      :ok
    end
  end

  # Only the gate walk needs a snapshot codec; the laws candidates are
  # plain maps and travel as they are.
  defp snapshot_opts("gate"), do: GateSnapshot.opts()
  defp snapshot_opts(_other), do: []

  # The registry of spaces a job may name. A new space is one entry here:
  # its module trio and its cases builder over recorded corpora. Both
  # corpora are Gate 0-split before the walk sees them: the search mines
  # the optimise side only — what a claim is earned on stays out of it.
  defp plan("laws", args) do
    law_id = args["law_id"]

    rows = LawOutcomes.corpus(law_id, tenant: args["tenant"])
    splits = LawOutcomes.split_files(Enum.map(rows, & &1.file))

    cases =
      rows
      |> Enum.filter(&(Map.fetch!(splits, &1.file) == :optimise))
      |> Enum.map(fn row ->
        %{line_text: row.line_text, outcome: row.outcome, file: row.file, law_id: row.law_id}
      end)

    {:ok,
     %{
       space: Induction.Space,
       proposers: [Induction.Proposers],
       scorer: Induction.Scorer,
       cases: cases,
       digest: LawOutcomes.corpus_digest(cases),
       context: %{
         law_id: law_id,
         tier: :likely,
         paths: [],
         proposals_per_generation: args["proposals_per_generation"] || 16
       }
     }}
  end

  defp plan("gate", args) do
    with {:ok, root} <- GateOutcomes.root_model() do
      cases = GateOutcomes.cases(GateOutcomes.corpus(tenant: args["tenant"]), root)

      {:ok,
       %{
         space: GateSpace,
         proposers: [AshDecisions.Induction.Proposers],
         scorer: AshDecisions.Induction.Scorer,
         cases: cases,
         digest: GateOutcomes.corpus_digest(cases),
         context: %{
           decision: "Gate",
           model: root,
           baseline_rule_count: AshDecisions.Induction.Space.rule_count(root, "Gate"),
           allowed_values: GateOutcomes.allowed_values(),
           proposals_per_generation: args["proposals_per_generation"] || 8
         }
       }}
    end
  end

  defp plan(_other, _args), do: {:error, :unknown_space}
end
