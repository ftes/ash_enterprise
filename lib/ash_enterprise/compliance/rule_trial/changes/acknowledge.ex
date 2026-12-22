defmodule AshEnterprise.Compliance.RuleTrial.Changes.Acknowledge do
  @moduledoc """
  What an acknowledgement is checked against, in its own transaction and after the tenant's
  audit lock, so that a measurement or a promotion at the same time is seen or waits:

    * the person may read the flip;
    * a flip of high severity does not arrive in a batch, whoever made the batch;
    * the report could still be used (`AshEnterprise.Compliance.RuleTrial.Gate`).
  """

  use Ash.Resource.Change

  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Compliance.RuleTrial.Gate
  alias AshEnterprise.Compliance.RuleTrialFlip

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      :ok = LockOrder.audit_lock!(changeset.tenant)

      with {:ok, flip} <- flip(changeset, context.actor),
           :ok <- alone(changeset, flip),
           {:ok, _revision} <- Gate.check(flip.rule_trial) do
        Ash.Changeset.force_change_attribute(
          changeset,
          :acknowledged_by_id,
          context.actor.id
        )
      else
        {:error, refusal} ->
          Ash.Changeset.add_error(changeset, field: :rule_trial_flip_id, message: text(refusal))
      end
    end)
  end

  defp flip(changeset, actor) do
    id = Ash.Changeset.get_attribute(changeset, :rule_trial_flip_id)

    case Ash.get(RuleTrialFlip, id,
           actor: actor,
           tenant: changeset.tenant,
           load: [:high_severity, :rule_trial],
           not_found_error?: false
         ) do
      {:ok, %{rule_trial: %{}} = flip} -> {:ok, flip}
      _not_readable -> {:error, "does not exist"}
    end
  end

  defp alone(%{context: %{bulk_create: _batch}}, %{high_severity: high}) when high != false,
    do: {:error, "a flip of high severity is acknowledged on its own, not in a batch"}

  defp alone(_changeset, _flip), do: :ok

  defp text(message) when is_binary(message), do: message
  defp text(refusal), do: Gate.message(refusal)
end
