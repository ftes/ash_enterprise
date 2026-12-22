defmodule AshEnterprise.Mdm.Changes.RescoreWaiting do
  @moduledoc """
  Once a person puts proposed rules in force, the pairs still waiting are scored
  again under them (`AshEnterprise.Mdm.RescoreWorker`). The job is enqueued in the
  activation's transaction: an activation that rolls back enqueues nothing.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Mdm.RescoreWorker

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, proposal ->
      with {:ok, _job} <-
             Oban.insert(RescoreWorker.new_for(proposal.rule_set_id, changeset.tenant)),
           do: {:ok, proposal}
    end)
  end
end
