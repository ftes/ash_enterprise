defmodule Battery.Platform.Changes.ReturnAuditMetadata do
  @moduledoc false
  # Puts the audit metadata the action's changes stamped on the record it returns
  # (`__metadata__.audit_metadata`), for a grant source with no event log.
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, record ->
      {:ok,
       Ash.Resource.put_metadata(
         record,
         :audit_metadata,
         changeset.context[:ash_events_metadata]
       )}
    end)
  end
end
