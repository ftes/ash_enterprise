defmodule AshEnterprise.Execution.Changes.FileContradiction do
  @moduledoc """
  On `complete_external`: when what the outside system reports contradicts what a final row
  records, files a finding, so a person finds out.

  The row does not change. Its late evidence is appended to `evidence`
  (`AshAgent.Invocation.Changes.CompleteExternal`), where nobody looks unless they open the
  row. But one of the two is wrong: an effect recorded as failed may have happened, and its
  request may have been made again since; one recorded as succeeded may not have.

  It is an `ash_compliance` finding for the reasons
  `AshEnterprise.Bpmn.Changes.RecordUnassignableFinding` gives: that is the record people
  already read and export, and the attention list shows it. One per row, under the control
  `"execution:outcome"`: another callback that says the same moves `last_seen_at`. It is
  `:noncompliant`, because a check was made and failed: the record and the outside system
  disagree. Nothing resolves it by itself.

  Filed in the update's transaction, so it is there whenever the evidence is. It names the
  row and its target, never what was sent or what came back.
  """

  use Ash.Resource.Change

  alias AshCompliance.Evidence.Failure

  @control "execution:outcome"
  @subject_type "invocation_outcome"
  @gap "outcome_contradicted"
  @not_succeeded [:failed, :rejected, :stale, :cancelled]

  @impl true
  def change(changeset, _opts, _context) do
    outcome = Ash.Changeset.get_argument(changeset, :outcome)

    if contradicts?(changeset.data.status, outcome) do
      via = Ash.Changeset.get_argument(changeset, :via)
      Ash.Changeset.after_action(changeset, fn _changeset, row -> file(row, outcome, via) end)
    else
      changeset
    end
  end

  @doc "Whether an `outcome` learned now contradicts a row that is final as `status`."
  @spec contradicts?(atom(), :succeeded | :failed) :: boolean()
  def contradicts?(:succeeded, :failed), do: true
  def contradicts?(status, :succeeded) when status in @not_succeeded, do: true
  def contradicts?(_status, _outcome), do: false

  defp file(row, outcome, via) do
    grain = %{
      organization_id: row.organization_id,
      control_id: @control,
      subject_type: @subject_type,
      subject_id: row.id
    }

    opened =
      Failure.open(grain,
        producer: "ash_enterprise.execution",
        gap: @gap,
        explanation:
          "Invocation #{row.id} of #{row.target} is recorded as #{row.status}, but later " <>
            "evidence (#{via}) says it #{outcome}. The record was not changed. " <>
            "Check with the outside system which is right."
      )

    with {:ok, _finding} <- opened, do: {:ok, row}
  end
end
