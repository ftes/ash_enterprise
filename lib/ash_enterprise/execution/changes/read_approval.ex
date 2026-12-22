defmodule AshEnterprise.Execution.Changes.ReadApproval do
  @moduledoc """
  On `apply_decision`: reads the row's approval task and hands the fragment the outcome
  to apply (`AshAgent.Invocation.Changes.ApplyDecision`), never taking one from the
  caller.

  Runs in the update's transaction, before the fragment reads its arguments (a
  `before_action` hook prepended ahead of the fragment's). This is action logic, not a
  policy check, so it may read.

    * **Approved** by a person who may still approve
      (`AshEnterprise.Execution.Approval.approver_holds?/2`, under the posture in
      force) and, under four eyes, is not the requester where the rule excludes
      them: `:approved`, with the decider, and `approval_basis` recording what it
      rests on (`AshAgent.Invocation.Approval.basis/3`: `:confirm`, `:four_eyes`,
      `:small_team` or `:implementation`). The fragment then checks that the
      approval still binds the request (its digest, recomputed from the row, the
      target as declared now and the subject as it stands now) and makes the row
      `ready`, or `stale`.
    * Approved by anyone else: `stale`, `error_code` `"approved_by_requester"` or
      `"approver_unauthorized"`. The approval is not the one asked for, so the row asks
      no further; the requester may ask again.
    * **Rejected**: `:rejected`.
    * **More information asked for** (`HumanTask.request_info`): `:request_info`. The
      row waits on the requester, who is asked in the same transaction
      (`AshEnterprise.Execution.Changes.OpenInfoTask`); it is not a decision, so
      nothing about the approver is checked or recorded on the row.
    * The task expired, or `approval_expires_at` passed with no decision: `stale`,
      `"approval_expired"`. The task was cancelled: `stale`, `"approval_withdrawn"`.
    * Otherwise (still open) the update is refused and writes nothing.

  Whatever is applied, the task that decided it is recorded as `approval_task_id`.

  The fault point `:invocation_decision_applying` fires once the decision is read and
  before it is written, so a test can fail the application and check that the next
  sweep applies it (`AshEnterprise.Faults`; a no-op outside the test configuration).
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution.{Approval, EditSet}
  alias AshEnterprise.Faults

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &read/1, prepend?: true)
  end

  defp read(changeset) do
    row = changeset.data

    case approval_task(row, changeset.tenant) do
      {:ok, task} ->
        case row |> decision(task, DateTime.utc_now()) |> check_edit_set(row, changeset.tenant) do
          {:ok, outcome, decider_id, error_code} ->
            Faults.point(:invocation_decision_applying)

            changeset
            |> Ash.Changeset.force_set_argument(:outcome, outcome)
            |> Ash.Changeset.force_set_argument(:decided_by_id, decider_id)
            |> Ash.Changeset.force_change_attributes(%{
              approval_task_id: task && task.id,
              approval_basis:
                if(outcome == :approved,
                  do:
                    AshAgent.Invocation.Approval.basis(row, decider_id, tenant: changeset.tenant)
                ),
              error_code: error_code,
              approved_edit_set_digest: edit_set_digest(row, outcome, changeset.tenant)
            })

          {:error, message} ->
            Ash.Changeset.add_error(changeset, field: :outcome, message: message)
        end

      {:error, error} ->
        Ash.Changeset.add_error(changeset, field: :outcome, message: Exception.message(error))
    end
  end

  # An approval that was bound to an edit set holds only while the set is the same
  # (`AshEnterprise.Execution.EditSet.stale_reason/2`): otherwise what would be applied is not what
  # was approved, and the row is stale.
  defp check_edit_set({:ok, :approved, _decider, _code} = approved, row, tenant) do
    case EditSet.stale_reason(row, tenant) do
      nil -> approved
      reason -> {:ok, :stale, nil, reason}
    end
  end

  defp check_edit_set(other, _row, _tenant), do: other

  # What an approval is bound to: the edit set's keyed digest when the run's edits already
  # exist to be read, and nothing when they do not (a request approved before it ran).
  defp edit_set_digest(row, :approved, tenant) do
    case EditSet.current_digest(row, tenant) do
      {:ok, digest} -> digest
      {:incomplete, _reasons} -> nil
    end
  end

  defp edit_set_digest(row, _outcome, _tenant), do: row.approved_edit_set_digest

  @doc "The latest approval task of invocation `row`, read with the engine's authority."
  @spec approval_task(Ash.Resource.record(), term()) :: {:ok, struct() | nil} | {:error, term()}
  def approval_task(row, tenant) do
    subject_type = to_string(row.__struct__)
    key = Approval.key()

    HumanTask
    |> Ash.Query.filter(
      subject_type == ^subject_type and subject_id == ^row.id and node_id == ^key
    )
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one(authorize?: false, tenant: tenant)
  end

  defp decision(row, %{status: :completed, outcome: "approved", decided_by_id: decider}, _now) do
    cond do
      Approval.approver_holds?(row, decider) ->
        {:ok, :approved, decider, nil}

      row.approval_mode == :four_eyes and decider == row.owner_id ->
        {:ok, :stale, nil, "approved_by_requester"}

      true ->
        {:ok, :stale, nil, "approver_unauthorized"}
    end
  end

  defp decision(_row, %{status: :completed, outcome: "rejected", decided_by_id: decider}, _now),
    do: {:ok, :rejected, decider, "approval_rejected"}

  defp decision(_row, %{status: :completed, outcome: "request_info"}, _now),
    do: {:ok, :request_info, nil, nil}

  defp decision(_row, %{status: :completed, outcome: "expired"}, _now),
    do: {:ok, :stale, nil, "approval_expired"}

  defp decision(_row, %{status: :cancelled}, _now), do: {:ok, :stale, nil, "approval_withdrawn"}

  defp decision(row, _open_or_missing, now) do
    case row.approval_expires_at do
      %DateTime{} = at ->
        if DateTime.compare(at, now) == :gt,
          do: {:error, "no decision to apply yet"},
          else: {:ok, :stale, nil, "approval_expired"}

      nil ->
        {:error, "no decision to apply yet"}
    end
  end
end
