defmodule AshEnterprise.Induction.Changes.StartRederivation do
  @moduledoc """
  Queues the search of an `AshEnterprise.Induction.Rederivation`, in the transaction that
  records it. A hook, so a replay of the row queues nothing.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Induction.RederiveWorker

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, row ->
      args = %{"id" => row.id, "tenant" => row.organization_id}

      with {:ok, _job} <- args |> RederiveWorker.new() |> Oban.insert(), do: {:ok, row}
    end)
  end
end
