defmodule AshEnterprise.Audit.Changes.AuditLockBeforeCreate do
  @moduledoc """
  Takes the audit lock of an audited create before its row is written
  (`AshEnterprise.Audit.LockOrder`).

  AshEvents writes a create's row first, because the event needs the row's id, and takes the
  lock as it records the event. A create that meets a row holds it by then: an upsert has
  locked the one it updates, and an insert the key another transaction is inserting. A writer
  in the usual order holds the lock and waits for that row, and Postgres ends one of the two.

  Applied by `AshEnterprise.Platform.Resource` to every audited resource, after its other
  audit changes, so that nothing an action does before its write runs under the lock unless a
  resource-wide change of its own does. It is the lock the event takes, so it adds a query and
  no wait. An action that writes no event (`ignore_actions`) takes none.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Audit.LockOrder

  @impl true
  def change(%{action: %{manual: {AshEvents.CreateActionWrapper, opts}}} = changeset, _, _) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      :ok = LockOrder.event_lock!(changeset, opts)
      changeset
    end)
  end

  def change(changeset, _opts, _context), do: changeset

  # Reads no clock and no row.
  @impl true
  def temporal_safe?(_opts), do: true
end
