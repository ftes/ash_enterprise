defmodule AshEnterprise.Planning.Changes.EnqueueSolve do
  @moduledoc """
  Enqueues the solve of a run that was just asked for (`AshEnterprise.Planning.RunWorker`), in
  the transaction that writes the run:

      change Changes.EnqueueSolve, on: [:create]

  So there is never a requested run nobody will solve, nor a job whose run was not written. A
  job that cannot be written undoes the request. The job holds the run's id and nothing else,
  and the worker solves one run at a time, however many are asked for.

  Asking is all this does. The worker prepares, solves and checks; a candidate it proposes
  still waits for a person to approve and apply it.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Planning.RunWorker

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, run ->
      with {:ok, _job} <- RunWorker.enqueue(run.id), do: {:ok, run}
    end)
  end
end
