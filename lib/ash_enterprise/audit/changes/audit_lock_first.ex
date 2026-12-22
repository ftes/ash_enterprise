defmodule AshEnterprise.Audit.Changes.AuditLockFirst do
  @moduledoc """
  Takes the tenant's audit lock before anything else the action's transaction does
  (`AshEnterprise.Audit.LockOrder`): for an action in which a package locks rows before the
  audited write. Declared before the change that locks them.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Audit.LockOrder

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(
      changeset,
      fn changeset ->
        :ok = LockOrder.audit_lock!(changeset.tenant)
        changeset
      end,
      prepend?: true
    )
  end
end
