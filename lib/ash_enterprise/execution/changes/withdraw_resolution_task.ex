defmodule AshEnterprise.Execution.Changes.WithdrawResolutionTask do
  @moduledoc """
  On `complete_external`: when the outside system answers first, takes back the question a
  person was asked about the row's unknown outcome
  (`AshEnterprise.Execution.Changes.OpenResolutionTask`), in the same transaction.

  Without it the task stayed on the administrators' lists, and kept reminding and
  escalating, about a row nobody can settle any more
  (`AshEnterprise.Execution.Recovery.settle/1` refuses with `:outcome_known`).

  A task already decided is left as it is: who decided it, and how, stays on record, and
  what the outside system reported stands. No lock is taken here. The row's audited update
  holds the tenant's audit lock by now (`AshEnterprise.Audit.EventLog`, "Lock order"), and a
  decision takes the same one, so this reads the task either before it is decided, and the
  decision is then refused, or after.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution.Resolution

  @impl true
  def change(%{data: %{status: :outcome_unknown}} = changeset, _opts, context) do
    Ash.Changeset.after_action(changeset, fn changeset, row ->
      opts = [
        reason: "the outside system reported the outcome",
        actor: context.actor,
        tenant: changeset.tenant
      ]

      changeset
      |> open_tasks(row)
      |> Enum.reduce_while({:ok, row}, &withdraw(&1, &2, opts))
    end)
  end

  def change(changeset, _opts, _context), do: changeset

  defp withdraw(task, ok, opts) do
    case AshBpmn.withdraw_task(task, opts) do
      {:ok, _withdrawn} -> {:cont, ok}
      {:error, error} -> {:halt, {:error, error}}
    end
  end

  defp open_tasks(changeset, row) do
    subject_type = to_string(row.__struct__)
    key = Resolution.key()

    HumanTask
    |> Ash.Query.filter(
      subject_type == ^subject_type and subject_id == ^row.id and node_id == ^key and
        status in [:open, :claimed]
    )
    |> Ash.read!(authorize?: false, tenant: changeset.tenant)
  end
end
