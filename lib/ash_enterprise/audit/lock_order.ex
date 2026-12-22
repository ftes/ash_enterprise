defmodule AshEnterprise.Audit.LockOrder do
  @moduledoc """
  The tenant's audit lock first, rows after it.

  An audited update takes its tenant's advisory lock and then writes its row
  (`AshEnterprise.Audit.EventLog`, "Lock order"). A transaction that locks a row first and
  writes something audited afterwards takes the same two the other way round, and where they
  meet on one row Postgres ends one of them with `40P01`. So:

    * **a row lock is taken with `lock_rows/3`**, never with `Ash.Query.lock/2` on its own;
    * **an action whose package code locks rows** (`AshPlanning.Changes.ApplyCandidate`) takes
      the audit lock before it, with `AshEnterprise.Audit.Changes.AuditLockFirst`;
    * **a package that opens the transaction itself** (`ash_bpmn`'s token steps, sweeps and
      timers, and the discarding of its definitions' drafts and `ash_decisions`') is given
      `audit_lock!/1` to call first: its `host_lock`, in `config/config.exs`;
    * **an audited create**, whose row AshEvents writes before the event, takes the event's
      lock before the row: `AshEnterprise.Audit.Changes.AuditLockBeforeCreate`, which the
      platform's base resource puts on every audited resource.

  `AshEnterprise.Audit.LockOrderTest` finds a row lock taken any other way.

  This holds for a `FOR SHARE` too. Two of them never wait for each other, but a shred of the
  scope one reads, or an edit of the task one keeps still, holds the audit lock and waits for
  it.

  The lock is the one every audited write of the tenant takes anyway, held until the
  transaction ends. Taking it earlier makes other writers wait that much longer, so nothing
  slow belongs between it and the write.
  """

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Repo
  alias AshEnterprise.Repo.AdvisoryLock

  @doc """
  Waits for `tenant`'s audit lock and holds it until the enclosing transaction ends. Taking it
  again in one transaction costs a query and waits for nothing.

  `nil` takes none: a record of no tenant (a raw landing) is not audited, and nothing else is
  written with it.
  """
  @spec audit_lock!(Ash.ToTenant.t() | nil) :: :ok
  def audit_lock!(nil), do: :ok

  # `Person` stands for any resource scoped to a tenant: the key is the tenant's alone.
  def audit_lock!(tenant),
    do: AdvisoryLock.xact_lock_audit_log!(Person, Ash.ToTenant.to_tenant(tenant, Person))

  @doc """
  Waits for the lock AshEvents takes to record `changeset`'s event, and holds it until the
  enclosing transaction ends. `wrapper` is the options of the action's AshEvents wrapper,
  which name the log's key generator.

  Outside a transaction it takes none, because Postgres would release it at once: such a write
  holds no row while it waits either.
  """
  @spec event_lock!(Ash.Changeset.t(), keyword()) :: :ok
  def event_lock!(changeset, wrapper) do
    if Repo.in_transaction?() do
      generator = Keyword.fetch!(wrapper, :advisory_lock_key_generator)
      default = Keyword.fetch!(wrapper, :advisory_lock_key_default)

      changeset |> generator.generate_key!(default) |> AdvisoryLock.xact_lock_key!()
    else
      :ok
    end
  end

  @doc """
  Takes `tenant`'s audit lock, and gives back `query` locking the rows it reads. Read it in the
  same transaction.
  """
  @spec lock_rows(Ash.Query.t(), :for_update | String.t(), Ash.ToTenant.t() | nil) ::
          Ash.Query.t()
  def lock_rows(query, mode, tenant) do
    :ok = audit_lock!(tenant)
    Ash.Query.lock(query, mode)
  end
end
