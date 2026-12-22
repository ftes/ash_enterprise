defmodule AshEnterprise.Compliance.RuleTrial.Gate do
  @moduledoc """
  Whether an act may rest on a rule trial: the one question the acknowledgement of a flip and
  putting the draft into force both ask, in the act's own transaction.

  A report is refused when it is

    * **missing**, or **errored**: nothing was measured;
    * **failed**: the draft could not answer for a recorded case;
    * **malformed**: a kind is not counted, or the flips stored are not the ones reported;
    * **superseded**: the draft has been measured again since;
    * **stale**: the draft's rules, or what the organization would decide by with the draft in
      force, are no longer what was measured. The second one moves without the draft: another
      rule set went into force, a waiver was approved or ran out, a profile changed;
    * **spent**: the revision is in force, or was retired or revoked.

  Whatever cannot be read here refuses too. Evaluations recorded after the measurement do not
  make a report stale: they arrive all the time, and the report says when it was measured.

  Putting the draft into force asks one question more, `other_hands/2`: whether the person
  acting is one of its authors. Acknowledging a flip does not ask it.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshCompliance.Authorship
  alias AshCompliance.Resources.RuleSetRevision
  alias AshCompliance.RuleSet.Trial
  alias AshEnterprise.Compliance.{RuleTrial, RuleTrialFlip}
  alias AshEnterprise.Compliance.RuleTrial.Measurement

  require Ash.Query

  @open [:draft, :validated, :approved]

  @type refusal ::
          :missing
          | {:errored, String.t()}
          | {:failed, pos_integer()}
          | :malformed
          | :superseded
          | :stale
          | {:spent, atom()}
          | Authorship.refusal()

  @doc "Whether a revision has yet to go into force, and so can be measured."
  defguard is_open(status) when status in @open

  @doc """
  `{:ok, revision}` when an act may rest on `trial`, with the draft as it is now, or the
  refusal.
  """
  @spec check(Ash.Resource.record() | nil) :: {:ok, struct()} | {:error, refusal()}
  def check(nil), do: {:error, :missing}

  # A fact about the rows, whoever asks, so these reads are the platform's: what the caller may
  # do is decided by the act's own policies.
  def check(%RuleTrial{} = trial) do
    with :ok <- measured(trial),
         :ok <- whole(trial),
         :ok <- newest(trial),
         {:ok, revision} <- revision(trial),
         :ok <- current(trial, revision),
         do: {:ok, revision}
  end

  defp measured(%{error: error}) when is_binary(error), do: {:error, {:errored, error}}

  defp measured(%{counts: counts}) do
    counts = Map.new(counts || %{}, fn {kind, n} -> {to_string(kind), n} end)
    numbers = Enum.map(Trial.kinds(), &counts[to_string(&1)])

    cond do
      not Enum.all?(numbers, &(is_integer(&1) and &1 >= 0)) -> {:error, :malformed}
      counts["failed"] > 0 -> {:error, {:failed, counts["failed"]}}
      true -> :ok
    end
  end

  defp whole(trial) do
    flips =
      RuleTrialFlip
      |> Ash.Query.filter(rule_trial_id == ^trial.id)
      |> Ash.read!(authorize?: false, tenant: trial.organization_id)

    if digest(flips) == trial.flips_digest, do: :ok, else: {:error, :malformed}
  end

  defp newest(trial) do
    newest =
      RuleTrial
      |> Ash.Query.for_read(:for_revision, %{rule_set_revision_id: trial.rule_set_revision_id})
      |> Ash.Query.limit(1)
      |> Ash.read_one!(authorize?: false, tenant: trial.organization_id)

    if newest && newest.id == trial.id, do: :ok, else: {:error, :superseded}
  end

  defp revision(trial) do
    RuleSetRevision
    |> Ash.Query.filter(
      id == ^trial.rule_set_revision_id and organization_id == ^trial.organization_id
    )
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil -> {:error, :stale}
      %{status: status} = revision when is_open(status) -> {:ok, revision}
      %{status: status} -> {:error, {:spent, status}}
    end
  end

  defp current(trial, revision) do
    case Measurement.hashes(revision, trial.organization_id) do
      {:ok, hashes} ->
        if hashes == Map.take(trial, [:candidate_hash, :effective_hash]),
          do: :ok,
          else: {:error, :stale}

      {:error, _no_longer_compiles} ->
        {:error, :stale}
    end
  end

  @doc "The digest of a report's flips, in their order."
  @spec digest([map()]) :: String.t()
  def digest(flips) do
    flips
    |> Enum.sort_by(& &1.position)
    |> Enum.map(
      &[&1.position, &1.kind, &1.severity, &1.control_id, &1.subject_type, &1.subject_id]
    )
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  @doc "How many of `trial`'s flips nobody has acknowledged."
  @spec missing(Ash.Resource.record()) :: non_neg_integer()
  def missing(trial) do
    RuleTrialFlip
    |> Ash.Query.filter(rule_trial_id == ^trial.id and not acknowledged)
    |> Ash.count!(authorize?: false, tenant: trial.organization_id)
  end

  @doc """
  Whether `actor` may put `revision` into force, going by who wrote it
  (`AshEnterprise.Compliance.Authorship`).
  """
  @spec other_hands(struct(), term()) :: :ok | {:error, Authorship.refusal()}
  def other_hands(revision, actor) do
    case Authorship.refusal(revision, actor) do
      nil -> :ok
      refusal -> {:error, refusal}
    end
  end

  @doc """
  A refusal in words, for the person acting, in the language of the process. What it says of
  the authors is about the reader alone: it names nobody.
  """
  @spec message(refusal() | {:unacknowledged, pos_integer()}) :: String.t()
  def message(:missing),
    do: dgettext("errors", "no rule trial: measure what this draft would change first")

  def message({:errored, error}),
    do: dgettext("errors", "the rule trial errored (%{error}): measure it again", error: error)

  def message({:failed, n}),
    do: dgettext("errors", "the draft could not answer %{n} recorded case(s)", n: n)

  def message(:malformed),
    do: dgettext("errors", "the rule trial is incomplete: measure it again")

  def message(:superseded),
    do: dgettext("errors", "the draft was measured again since: use the newest rule trial")

  def message(:stale),
    do: dgettext("errors", "the rules are no longer the ones this trial measured: measure again")

  def message({:spent, :active}),
    do: dgettext("errors", "the revision is active, not a draft")

  def message({:spent, :retired}),
    do: dgettext("errors", "the revision is retired, not a draft")

  def message({:spent, _revoked}),
    do: dgettext("errors", "the revision is revoked, not a draft")

  def message({:unacknowledged, n}),
    do: dgettext("errors", "%{n} flip(s) are not acknowledged", n: n)

  def message(:author) do
    dgettext(
      "errors",
      "you wrote these rules or worked on them: another person with the right to do it must put them into force"
    )
  end

  def message(:author_unknown) do
    dgettext(
      "errors",
      "it is not on record who wrote this draft: copy it to a new draft, and ask another person to put that one into force"
    )
  end

  def message(:not_a_person),
    do: dgettext("errors", "only a person with an active account can put rules into force")
end
