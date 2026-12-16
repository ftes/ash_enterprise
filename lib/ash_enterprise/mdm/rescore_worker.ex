defmodule AshEnterprise.Mdm.RescoreWorker do
  @moduledoc """
  Applies newly activated match rules to the pairs still waiting for a steward
  (ADR 0054). A pair is scored once, when it is found, so without this a learned
  rule set would reach new records only.

  `AshEnterprise.Mdm.MatchRuleProposal.activate` enqueues it, in the activation's
  own transaction, and `AshEnterprise.Mdm.LearnMatchRulesWorker` again at night
  while the rules in force are learned ones, so that a band table certified for
  them since reaches the queue too.

  A pair is scored again from what was recorded when it was judged
  (`AshMdm.Match.rescore/3`), never from its records, and banded under
  `AshEnterprise.Mdm.LearnedRules.band/2`:

    * still `review`: it stays in the queue with its new score;
    * `omit`: it leaves the queue, and its record stands alone;
    * `admit`: it merges, as a new pair would. Only a band table certified for
      these rules can say so.

  It also records the evidence to certify such a table, once there is some
  (`AshEnterprise.Mdm.LearnedRules.record_evidence/2`).

  A pair a person decided is never touched, nor is one that recorded too little
  to be scored by these rules: it waits as it was. Each pair settles in its own
  transaction, so a retry repeats nothing.
  """

  use Oban.Worker,
    queue: :mdm,
    max_attempts: 3,
    unique: [keys: [:rule_set_id], states: [:available, :scheduled, :retryable]]

  require Ash.Query
  require Logger

  alias AshEnterprise.Mdm.{BatchWorker, LearnedRules, MatchCandidate, MatchLearning}
  alias AshEnterprise.Mdm.{MatchRuleSet, People, StagedRecord}
  alias AshEnterprise.Mdm.People.Pipeline
  alias AshEnterprise.Platform.SystemActor

  @doc "The job for one rule set: its id and tenant, string-keyed."
  @spec new_for(String.t(), String.t()) :: Oban.Job.changeset()
  def new_for(rule_set_id, tenant), do: new(%{"rule_set_id" => rule_set_id, "tenant" => tenant})

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"rule_set_id" => id, "tenant" => tenant}}) do
    case MatchRuleSet.by_id(id, tenant: tenant, authorize?: false) do
      {:ok, %MatchRuleSet{status: :active} = rule_set} ->
        counts = run(rule_set, tenant)
        Logger.info("mdm waiting pairs scored again: #{inspect(counts)}")
        with {:ok, _run} <- LearnedRules.record_evidence(rule_set, tenant), do: :ok

      {:ok, _replaced_or_gone} ->
        :ok

      {:error, error} ->
        {:error, error}
    end
  end

  @doc "Scores every waiting pair of `rule_set` again, and counts what became of them."
  @spec run(MatchRuleSet.t(), term()) :: %{atom() => non_neg_integer()}
  def run(rule_set, tenant) do
    scored_by = MatchLearning.scored_by(rule_set.golden_resource, tenant)

    MatchCandidate
    # A pair drawn for a random check waits for its steward on the score it
    # was drawn on (`AshEnterprise.Mdm.Audit`).
    |> Ash.Query.filter(
      status == :pending and band == :review and is_nil(audit_of) and
        not is_nil(staged_record_id)
    )
    |> Ash.Query.sort(id: :asc)
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> Enum.flat_map(fn candidate ->
      case scored_by.(candidate) do
        {:ok, rules} -> [rescore(candidate, rules, rule_set, tenant)]
        :other -> []
      end
    end)
    |> Enum.frequencies()
  end

  defp rescore(candidate, scored_by, rule_set, tenant) do
    opts = [scored_by: scored_by, comparisons: candidate.comparisons]

    case AshMdm.Match.rescore(rule_set, candidate.explanation, opts) do
      {:ok, {score, explanation}} ->
        judged = %{
          score: score,
          explanation: explanation,
          comparisons: candidate.comparisons,
          rule_set_hash: rule_set.content_hash
        }

        settle(candidate, judged, tenant)

      {:error, {:not_replayable, _rules}} ->
        :not_scorable
    end
  end

  defp settle(candidate, judged, tenant) do
    case LearnedRules.band(struct!(candidate, judged), tenant) do
      {:ok, band} ->
        {:ok, outcome} =
          Ash.transact([MatchCandidate], fn ->
            candidate |> write!(Map.put(judged, :band, band), tenant) |> act(band, tenant)
          end)

        outcome

      {:error, reason} ->
        raise AshEnterprise.Mdm.MatchError,
          message: "banding failed for candidate #{candidate.id}: #{inspect(reason)}"
    end
  end

  defp act(_candidate, :review, _tenant), do: :review

  defp act(candidate, band, tenant) do
    staged = Ash.get!(StagedRecord, candidate.staged_record_id, tenant: tenant, authorize?: false)

    settled =
      if People.staged?(staged),
        do: Pipeline.settle!(candidate, staged, band, tenant),
        else: BatchWorker.settle!(candidate, staged, band, tenant)

    if settled == :waiting do
      write!(candidate, %{band: :review}, tenant)
      :review
    else
      band
    end
  end

  defp write!(candidate, attrs, tenant) do
    candidate
    |> Ash.Changeset.for_update(:rescore, attrs, tenant: tenant, actor: SystemActor.system())
    |> Ash.update!()
  end
end
