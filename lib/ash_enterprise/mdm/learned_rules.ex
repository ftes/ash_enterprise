defmodule AshEnterprise.Mdm.LearnedRules do
  @moduledoc """
  What learned match rules may do before their bands are earned (ADR 0054).

  A band table says where a score admits a pair, and it was published for the
  scores some rules gave. New weights move every score, so a table's thresholds
  say nothing about rules learned since. A person who activates a proposal
  (`AshEnterprise.Mdm.MatchRuleProposal`) takes on its rules, not a claim that
  yesterday's threshold still holds for them. So until a table is certified for
  exactly those rules, **what it would admit goes to a steward instead**. Pairs
  the table sends to review or omits are unaffected: nothing merges that way.

  Rules a person wrote (a seed, a version of their own) band as they always
  have: they are what the published table was chosen for.

  The instrument a certification names is the rule set
  (`AshEnterprise.Mdm.MatchObservation.instrument/1`), so the evidence for one
  set of rules certifies no other. `record_evidence/2` gathers that evidence
  from pairs people already decided, scored again under the new rules, so a
  reviewer may have a run to certify as soon as the rules are in force.
  """

  require Ash.Query

  alias AshEnterprise.Mdm.{Banding, MatchLearning, MatchObservation}
  alias AshEnterprise.Mdm.{MatchRuleProposal, MatchRuleSet}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality.Gate
  alias AshEnterprise.SystemOne.{Calibration, CalibrationInput, CalibrationRun}
  alias AshMdm.Tuning.Split

  # One more run is worth a reviewer's time once this many more pairs are decided.
  @new_evidence 10

  @doc """
  Bands a candidate, as `AshEnterprise.Mdm.Banding.band/3` does, except that
  learned rules admit nothing until a table is certified for them.
  """
  @spec band(Ash.Resource.record(), term()) ::
          {:ok, :admit | :review | :omit} | {:error, term()}
  def band(candidate, tenant) do
    with {:ok, :admit} <- Banding.band(candidate.score, tenant, banding_id: candidate.id) do
      if may_admit?(candidate.rule_set_hash, tenant), do: {:ok, :admit}, else: {:ok, :review}
    end
  end

  @doc "Whether the rules with this content hash may merge a pair with no person asked."
  @spec may_admit?(String.t() | nil, term()) :: boolean()
  def may_admit?(nil, _tenant), do: true
  def may_admit?(hash, tenant), do: not learned?(hash, tenant) or certified?(hash, tenant)

  @doc "Whether the rules with this content hash came from a proposal a person activated."
  @spec learned?(String.t(), term()) :: boolean()
  def learned?(hash, tenant) do
    ids =
      MatchRuleSet
      |> Ash.Query.filter(content_hash == ^hash)
      |> Ash.Query.select([:id])
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> Enum.map(& &1.id)

    MatchRuleProposal
    |> Ash.Query.filter(rule_set_id in ^ids and status == :activated)
    |> Ash.exists?(tenant: tenant, authorize?: false)
  end

  @doc "Whether the published band table has a certification in force for these rules."
  @spec certified?(String.t(), term()) :: boolean()
  def certified?(hash, tenant) do
    family = MatchObservation.family()

    family
    |> Gate.published_band_table(tenant)
    |> Gate.certified?(family, instrument: MatchObservation.instrument(hash))
  end

  @doc """
  Records a calibration run for learned rules that no table is certified for yet,
  from the pairs people decided, and returns `{:ok, run}`, or `{:ok, nil}` when
  there is nothing new to record.

  Only pairs the rules were not learned from count: the held-out side of the
  split, and pairs decided after these rules scored them. A pair nobody picked at
  random (an undone merge) is left out, as everywhere. Too few pairs is a run
  that proposes no table (`AshEnterprise.SystemOne.Calibration.record_run/2`).
  A person certifies a run, or nobody does.
  """
  @spec record_evidence(Ash.Resource.record(), term()) :: {:ok, struct() | nil} | {:error, term()}
  def record_evidence(%MatchRuleSet{content_hash: hash} = rule_set, tenant) do
    with true <- learned?(hash, tenant) and not certified?(hash, tenant),
         [_ | _] = pairs <- evidence(rule_set, tenant),
         true <- length(pairs) >= recorded(hash, tenant) + @new_evidence do
      record(rule_set, pairs, tenant)
    else
      _nothing_to_record -> {:ok, nil}
    end
  end

  defp evidence(rule_set, tenant) do
    for verdict <- MatchLearning.verdicts(rule_set.golden_resource, "", tenant),
        verdict.measure?,
        verdict.rule_set_hash == rule_set.content_hash or
          Split.side(verdict.id, MatchLearning.split_options()) == :held_out,
        {:ok, {score, _explanation}} <- [
          AshMdm.Match.rescore(rule_set, verdict.explanation,
            scored_by: verdict.scored_by,
            comparisons: verdict.comparisons
          )
        ] do
      %{
        "p" => at_most(score),
        "gold" => verdict.verdict == :match,
        "observation_id" => verdict.id
      }
    end
  end

  # The run's thresholds are floats, and the band table compares an exact score
  # with them. Rounded up, a pair just like the weakest one confirmed would sit
  # below the threshold it earned, so round down: below by less than 2^-53.
  @doc false
  @spec at_most(Decimal.t()) :: float()
  def at_most(score) do
    float = Decimal.to_float(score)

    if Decimal.gt?(Decimal.from_float(float), score),
      do: max(float - :math.pow(2, -53), 0.0),
      else: float
  end

  defp recorded(hash, tenant) do
    %{model_digest: digest} = MatchObservation.instrument(hash)

    CalibrationRun
    |> Ash.Query.filter(model_digest == ^digest)
    |> Ash.Query.select([:n])
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> Enum.map(& &1.n)
    |> Enum.max(fn -> 0 end)
  end

  defp record(rule_set, pairs, tenant) do
    instrument = MatchObservation.instrument(rule_set.content_hash)

    doc = %{
      "family" => MatchObservation.family(),
      "answer_kind" => "noul",
      "question_hashes" => [MatchObservation.question().question_hash],
      "model_version" => instrument.model_version,
      "model_digest" => instrument.model_digest,
      "runtime_version" => instrument.runtime_version,
      "region" => AshJudgments.Ledger.region!(),
      "tenant" => to_string(tenant),
      "created_by" => inspect(__MODULE__),
      "observations_digest" =>
        pairs
        |> Enum.map(& &1["observation_id"])
        |> Enum.sort()
        |> AshJudgments.Registry.Canonical.digest(),
      "pairs" => pairs
    }

    doc["family"]
    |> CalibrationInput.run_attrs(CalibrationInput.input(doc, Jason.encode!(doc)))
    |> Calibration.record_run(actor: SystemActor.process(), tenant: tenant)
    |> case do
      {:ok, run, _outcome} -> {:ok, run}
      {:error, error} -> {:error, error}
    end
  end
end
