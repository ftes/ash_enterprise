defmodule AshEnterprise.Repo.AdvisoryLock do
  @moduledoc """
  A Postgres session advisory lock around work that must not run twice at
  once but is too long to hold one transaction for — the MDM people sweep,
  which a mix task and the cron's job can both start for one tenant.

  The lock is database-wide, so it holds across nodes: the running
  application's Oban job and a `mix` VM on the same database exclude each
  other. It lives on one connection, so `with_try_lock/4` checks a
  connection out for the whole of `fun` (every Repo call `fun` makes from
  this process runs on it) and unlocks before giving it back. A crashed or
  killed holder loses its session, and Postgres releases the lock with it.

  Raw SQL by design: an advisory lock is a SQL-only feature on no Ash table
  (ash-discipline, exception 3). The key is two strings hashed by Postgres
  (`hashtext/1`), so a caller names a namespace and a key, never a number.
  """

  alias AshEnterprise.Repo

  # How long `fun` may hold the checked-out connection. DBConnection's own
  # default (15s) bounds the whole checkout, not one query, and a sweep with
  # real work in it runs for minutes.
  @default_timeout :timer.minutes(30)

  @doc """
  Waits for the `{namespace, key}` lock and holds it until the enclosing
  transaction ends. Raises outside a transaction, where Postgres would release
  the lock at once and protect nothing.
  """
  @spec xact_lock!(String.t(), String.t()) :: :ok
  def xact_lock!(namespace, key) when is_binary(namespace) and is_binary(key) do
    ensure_transaction!()
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))", [namespace, key])
    :ok
  end

  @doc """
  Waits for the lock `AshEvents` takes on an audited write to `resource` in
  `tenant`. The audit log keys it on the chain the event joins
  (`AshEvents.Chain.LockKeyGenerator`), and for a tenant's chain that is the key
  `AshEvents.AdvisoryLockKeyGenerator.Default` gives the tenant, which is the one
  taken here. Code that holds another lock across an audited write takes this one
  first, so every path orders them the same way.
  """
  @spec xact_lock_audit_log!(module(), term()) :: :ok
  def xact_lock_audit_log!(resource, tenant) do
    [_key1, _key2] =
      key =
      AshEvents.AdvisoryLockKeyGenerator.Default.generate_key!(
        %{resource: resource, tenant: tenant},
        0
      )

    xact_lock_key!(key)
  end

  @doc """
  Waits for the lock of a key an AshEvents key generator gave, one number or two, and holds it
  until the enclosing transaction ends. Raises outside a transaction, as `xact_lock!/2` does.
  """
  @spec xact_lock_key!(integer() | [integer()]) :: :ok
  def xact_lock_key!(key) do
    ensure_transaction!()

    case List.wrap(key) do
      [key1, key2] -> Repo.query!("SELECT pg_advisory_xact_lock($1, $2)", [key1, key2])
      [key] -> Repo.query!("SELECT pg_advisory_xact_lock($1)", [key])
    end

    :ok
  end

  defp ensure_transaction! do
    if not Repo.in_transaction?() do
      raise ArgumentError, "a transaction-scoped advisory lock needs a transaction"
    end
  end

  @doc """
  Runs `fun` while holding the `{namespace, key}` lock: `{:ok, fun_result}`,
  or `:busy` without running it when another session holds the lock.

  `:timeout` bounds how long `fun` may hold the connection (default 30
  minutes); past it the connection is dropped, and the lock with it.
  """
  @spec with_try_lock(String.t(), String.t(), (-> result), keyword()) :: {:ok, result} | :busy
        when result: term()
  def with_try_lock(namespace, key, fun, opts \\ [])
      when is_binary(namespace) and is_binary(key) and is_function(fun, 0) do
    Repo.checkout(
      fn ->
        %{rows: [[locked?]]} =
          Repo.query!("SELECT pg_try_advisory_lock(hashtext($1), hashtext($2))", [namespace, key])

        if locked? do
          try do
            {:ok, fun.()}
          after
            # Not the bang form: a connection that died under `fun` took the
            # lock with it, and its error is the one worth raising.
            _ =
              Repo.query("SELECT pg_advisory_unlock(hashtext($1), hashtext($2))", [namespace, key])
          end
        else
          :busy
        end
      end,
      timeout: Keyword.get(opts, :timeout, @default_timeout)
    )
  end
end
