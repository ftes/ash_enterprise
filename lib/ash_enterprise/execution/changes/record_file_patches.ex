defmodule AshEnterprise.Execution.Changes.RecordFilePatches do
  @moduledoc """
  A run that completes keeps its workspace's change as its patch set, after the transaction
  that completed it (`AshEnterprise.Execution.RecordFilePatches`). Git runs outside the
  transaction, and a failure leaves the run completed and its file edits "not recorded": the
  edit set says so, it is never read as "no changes".
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_transaction(changeset, fn _changeset, result ->
      case result do
        {:ok, %{status: :completed} = run} ->
          AshEnterprise.Execution.RecordFilePatches.run_logged(run)

        _other ->
          :ok
      end

      result
    end)
  end

  @impl true
  def atomic(_changeset, _opts, _context), do: :ok
end
