defmodule AshEnterprise.Compliance.RuleTrial.Changes.PutIntoForce do
  @moduledoc """
  Puts a measured draft into force, in one transaction.

  The tenant's audit lock comes first (`AshEnterprise.Audit.LockOrder`). Measuring,
  acknowledging and this act are audited writes of the same tenant, so they happen one after
  the other, and everything below reads what the earlier one left. Then:

    1. the report is checked again as it is now (`AshEnterprise.Compliance.RuleTrial.Gate`);
    2. the person acting is not one of the draft's authors, and the draft says who they are
       (`AshEnterprise.Compliance.Authorship`). The activation in step 4 asks again, as it does
       for any other caller;
    3. every flip has its acknowledgement, or the act says how many have none;
    4. the draft goes through the package's own lifecycle to `active`, which retires the
       revision it replaces, and the organization's bundle is compiled and activated. All of it
       as the person acting, so the package's write scope holds: a revision that belongs to
       every organization is refused;
    5. the bundle that came out decides by the rules that were measured. It is compiled from
       what is active, not from the draft, so this is where a rule set put into force at the
       same moment by other code is seen;
    6. the bundles it replaces are retired.

  Any refusal leaves everything as it was.
  """

  use Ash.Resource.Change

  alias AshCompliance.Domain
  alias AshCompliance.Resources.PolicyBundle
  alias AshCompliance.RuleSet.Trial
  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Compliance.RuleTrial
  alias AshEnterprise.Compliance.RuleTrial.Gate

  require Ash.Query

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      :ok = LockOrder.audit_lock!(changeset.tenant)
      as = [actor: context.actor, authorize?: true]

      with %RuleTrial{} = trial <- fresh(changeset),
           {:ok, revision} <- Gate.check(trial),
           :ok <- Gate.other_hands(revision, context.actor),
           :ok <- acknowledged(trial),
           {:ok, _active} <- activate(revision, as),
           {:ok, bundle} <- compile(trial, as),
           :ok <- as_measured(trial, bundle),
           {:ok, bundle} <- Domain.activate_policy_bundle(bundle, as),
           :ok <- retire_others(bundle, as) do
        Ash.Changeset.force_change_attributes(changeset, %{
          put_into_force_at: DateTime.utc_now(),
          put_into_force_by_id: context.actor.id,
          policy_bundle_id: bundle.id
        })
      else
        nil -> refuse(changeset, Gate.message(:missing))
        {:error, %{__exception__: true} = error} -> Ash.Changeset.add_error(changeset, error)
        {:error, refusal} -> refuse(changeset, Gate.message(refusal))
      end
    end)
  end

  # The row as it is under the lock, not as the caller has it.
  defp fresh(%{data: data, tenant: tenant}),
    do: Ash.get!(RuleTrial, data.id, authorize?: false, tenant: tenant, not_found_error?: false)

  defp acknowledged(trial) do
    case Gate.missing(trial) do
      0 -> :ok
      n -> {:error, {:unacknowledged, n}}
    end
  end

  defp activate(%{status: :draft} = revision, as) do
    with {:ok, revision} <- Domain.validate_rule_set_revision(revision, as),
         do: activate(revision, as)
  end

  defp activate(%{status: :validated} = revision, as) do
    with {:ok, revision} <- Domain.approve_rule_set_revision(revision, as),
         do: activate(revision, as)
  end

  defp activate(%{status: :approved} = revision, as),
    do: Domain.activate_rule_set_revision(revision, as)

  defp compile(trial, as) do
    Domain.compile_policy_bundle(
      %{
        organization_id: trial.organization_id,
        label: "#{trial.revision_name} #{trial.revision}"
      },
      as
    )
  end

  defp as_measured(trial, bundle) do
    with {:ok, decoded} <- AshRules.Ir.decode(bundle.rules_json),
         true <- Trial.rules_hash(decoded) == trial.effective_hash do
      :ok
    else
      _other_rules -> {:error, :stale}
    end
  end

  defp retire_others(bundle, as) do
    PolicyBundle
    |> Ash.Query.filter(
      organization_id == ^bundle.organization_id and status == :active and is_nil(scheme) and
        id != ^bundle.id
    )
    |> Ash.read!(as)
    |> Enum.reduce_while(:ok, fn former, :ok ->
      case Domain.retire_policy_bundle(former, as) do
        {:ok, _retired} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp refuse(changeset, message),
    do: Ash.Changeset.add_error(changeset, field: :rule_set_revision_id, message: message)
end
