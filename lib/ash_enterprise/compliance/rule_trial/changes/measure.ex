defmodule AshEnterprise.Compliance.RuleTrial.Changes.Measure do
  @moduledoc """
  Runs the measurement (`AshEnterprise.Compliance.RuleTrial.Measurement`) and writes the
  report with its flips.

  The measurement runs after the caller is authorized and before the write's transaction
  opens, so no lock is held while the evaluations are answered again. The flips are written in
  the report's transaction: a report is never there without them.
  """

  use Ash.Resource.Change

  alias AshCompliance.Resources.RuleSetRevision
  alias AshEnterprise.Compliance.RuleTrial.{Gate, Measurement}
  alias AshEnterprise.Compliance.RuleTrialFlip

  import Gate, only: [is_open: 1]

  @impl true
  def change(changeset, _opts, context) do
    changeset
    |> Ash.Changeset.before_transaction(&measure(&1, context.actor))
    |> Ash.Changeset.after_action(&record_flips/2)
  end

  defp measure(%{valid?: false} = changeset, _actor), do: changeset

  defp measure(changeset, actor) do
    id = Ash.Changeset.get_attribute(changeset, :rule_set_revision_id)
    tenant = changeset.tenant

    # The organization's own. One that every organization has is not a person's to put into
    # force (`AshEnterprise.Compliance.ReadScope`), so there is nothing to measure it for.
    case Ash.get(RuleSetRevision, id, actor: actor, not_found_error?: false) do
      {:ok, %{organization_id: ^tenant, status: status} = revision} when is_open(status) ->
        report(changeset, revision, actor)

      {:ok, %{organization_id: ^tenant, status: status}} ->
        refuse(changeset, Gate.message({:spent, status}))

      _not_readable ->
        refuse(changeset, "does not exist")
    end
  end

  defp report(changeset, revision, actor) do
    cap = Ash.Changeset.get_argument(changeset, :cap)
    report = Measurement.run(revision, changeset.tenant, actor, cap)
    flips = report.flips |> Enum.with_index(1) |> Enum.map(&flip/1)

    changeset
    |> Ash.Changeset.force_change_attributes(
      Map.take(report, [:candidate_hash, :effective_hash, :error, :counts, :sample, :warnings])
    )
    |> Ash.Changeset.force_change_attributes(%{
      revision_name: revision.name,
      revision: revision.revision,
      measured_at: DateTime.utc_now(),
      measured_by_id: actor.id,
      flips_digest: Gate.digest(flips)
    })
    |> Ash.Changeset.set_context(%{rule_trial_flips: flips})
  end

  defp flip({flip, position}) do
    flip
    |> Map.take([
      :kind,
      :severity,
      :control_id,
      :subject_type,
      :subject_id,
      :before,
      :after,
      :changed_rules,
      :evaluation_ids,
      :fact_snapshot_hash,
      :bundle_hash
    ])
    |> Map.merge(%{
      position: position,
      reason: flip.reason && to_string(flip.reason.code),
      reason_detail: flip.reason && flip.reason.detail
    })
  end

  # The platform's own write, of what the report the person was allowed to make found.
  defp record_flips(%{context: %{rule_trial_flips: flips}}, trial) do
    flips
    |> Enum.map(&Map.put(&1, :rule_trial_id, trial.id))
    |> Ash.bulk_create(RuleTrialFlip, :record,
      authorize?: false,
      tenant: trial.organization_id,
      stop_on_error?: true,
      return_errors?: true
    )
    |> case do
      %{status: :success} -> {:ok, trial}
      %{errors: errors} -> {:error, errors}
    end
  end

  defp refuse(changeset, message),
    do: Ash.Changeset.add_error(changeset, field: :rule_set_revision_id, message: message)
end
