defmodule AshEnterprise.Audit.LockOrderTest do
  @moduledoc """
  A row is locked after the tenant's audit lock (`AshEnterprise.Audit.LockOrder`), so every row
  lock in this application is taken through `LockOrder.lock_rows/3`. This reads the source for
  one that is not.

  `AshEnterprise.Durability.RowLockOrderTest` shows the writers meeting, and
  `AshEnterprise.Platform.TriggerLocksTest` holds AshOban's triggers to the same order.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Audit.Changes.AuditLockBeforeCreate
  alias AshEnterprise.Planning.Candidate
  alias AshEnterprise.Platform.Changes.StampCorrelation

  # `LockOrder` is the one place. The other two claim rows with `SKIP LOCKED`, which never
  # waits for a row, and no audited write touches those tables: the outbox the legacy
  # application writes, and Oban's jobs.
  @allowed ~w(
    lib/ash_enterprise/audit/lock_order.ex
    lib/ash_enterprise/ledger/user_drain_worker.ex
    lib/ash_enterprise/showcase/history/held_jobs.ex
  )

  test "no row is locked before the tenant's audit lock" do
    locking = for path <- Path.wildcard("lib/**/*.ex"), locks_rows?(File.read!(path)), do: path

    assert "lib/ash_enterprise/audit/lock_order.ex" in locking
    assert locking -- @allowed == []
  end

  test "the check sees each way of locking a row, and not the words in a doc" do
    for source <- [
          "query |> Ash.Query.lock(:for_update)",
          "Ash.Query.lock(query, \"FOR SHARE\")",
          "from(j in Job, lock: \"FOR UPDATE\")",
          "query |> lock(\"FOR NO KEY UPDATE\")",
          "Repo.query!(\"SELECT 1 FROM t FOR KEY SHARE\")",
          "Repo.query!(\"SELECT \#{x} FROM t\\n for update\")",
          "import Ash.Query, only: [lock: 2]"
        ] do
      assert locks_rows?(source), source
    end

    refute locks_rows?("@moduledoc \"takes a FOR SHARE lock\"")
    refute locks_rows?("LockOrder.lock_rows(query, \"FOR SHARE\", tenant)")
  end

  test "applying a plan takes the audit lock before the package locks the candidate" do
    changes =
      Candidate
      |> Ash.Resource.Info.changes(:update)
      |> Enum.map(fn %{change: {module, _opts}} -> module end)

    first = Enum.find_index(changes, &(&1 == AshEnterprise.Audit.Changes.AuditLockFirst))
    apply = Enum.find_index(changes, &(&1 == AshPlanning.Changes.ApplyCandidate))
    assert first < apply
  end

  test "every audited create takes the event's lock before its row" do
    creates =
      for domain <- Application.fetch_env!(:ash_enterprise, :ash_domains),
          resource <- Ash.Domain.Info.resources(domain),
          %{type: :create, manual: {AshEvents.CreateActionWrapper, _}} = action <-
            Ash.Resource.Info.actions(resource),
          do: {resource, action.name}

    assert {AshEnterprise.Security.RolePrivilege, :create} in creates

    out_of_order =
      for {resource, name} <- creates,
          hooks =
            for(
              %{change: {module, _opts}, on: on} <- Ash.Resource.Info.changes(resource),
              :create in on,
              module in [StampCorrelation, AuditLockBeforeCreate],
              do: module
            ),
          # The stamp gives the lock its key, so it comes first.
          hooks != [StampCorrelation, AuditLockBeforeCreate],
          do: {resource, name}

    assert out_of_order == []
  end

  defp locks_rows?(source) do
    {_ast, found?} =
      source
      |> Code.string_to_quoted!()
      |> Macro.prewalk(false, fn node, found? -> {strip(node), found? or locks?(node)} end)

    found?
  end

  # What a doc says is not what the code does, and a mode given to `lock_rows/3` is the rule.
  defp strip({:@, _, [{doc, _, _}]}) when doc in [:moduledoc, :doc, :typedoc], do: :doc

  defp strip({{:., _, [{:__aliases__, _, [:LockOrder]}, :lock_rows]}, _, _}), do: :in_order
  defp strip(node), do: node

  defp locks?({{:., _, [{:__aliases__, _, path}, :lock]}, _, _}), do: List.last(path) == :Query
  defp locks?({:lock, _, [_ | _] = args}), do: Enum.any?(args, &mode?/1)
  defp locks?({:import, _, [_module, [only: names]]}), do: Keyword.has_key?(names, :lock)
  defp locks?({:@, _, [{doc, _, _}]}) when doc in [:moduledoc, :doc, :typedoc], do: false
  defp locks?(text) when is_binary(text), do: mode?(text)
  defp locks?(_node), do: false

  defp mode?(text) when is_binary(text),
    do: text =~ ~r/\bfor\s+(no\s+key\s+)?update\b|\bfor\s+(key\s+)?share\b/i

  defp mode?(_other), do: false
end
