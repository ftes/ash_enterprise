defmodule AshEnterprise.Durability.CreateLockOrderTest do
  @moduledoc """
  An audited create takes its tenant's audit lock before its row is written
  (`AshEnterprise.Audit.Changes.AuditLockBeforeCreate`).

  Each pair here meets on one row. Before that change the create held the row, or its key, and
  waited for the lock, while the other held the lock and waited for the row.
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Security.{Role, RolePrivilege}

  require Ash.Query

  setup do
    admin = tenant!()
    opts = [tenant: admin.tenant, authorize?: false]
    %{org: admin.tenant, unit_id: admin.user.owning_business_unit_id, opts: opts, admin: admin}
  end

  test "a grant made again while its depth is changed: both stand, in turn", ctx do
    name = "Reader #{System.unique_integer([:positive])}"
    member!(ctx.admin, name, [{Role, :read, :global}])
    grant = RolePrivilege |> Ash.Query.filter(role.name == ^name) |> Ash.read_one!(ctx.opts)

    change = fn ->
      grant
      |> Ash.Changeset.for_update(:update, %{depth: :local}, ctx.opts)
      |> Ash.update()
    end

    # An upsert of the row the change updates.
    again = fn ->
      RolePrivilege
      |> Ash.Changeset.for_create(
        :create,
        %{role_id: grant.role_id, privilege_id: grant.privilege_id, depth: :global},
        ctx.opts
      )
      |> Ash.create()
    end

    assert {{:ok, %{depth: :local}}, {:ok, %{depth: :global}}} =
             in_turn(ctx.org, change, again)
  end

  test "one name given to two roles at once: the first has it, the second is told", ctx do
    name = "Role #{System.unique_integer([:positive])}"

    create = fn ->
      Role
      |> Ash.Changeset.for_create(
        :create,
        %{name: name, owning_business_unit_id: ctx.unit_id},
        ctx.opts
      )
      |> Ash.create()
    end

    # A transaction that has written something audited before its role.
    longer = fn ->
      Repo.transaction(fn ->
        :ok = LockOrder.audit_lock!(ctx.org)
        {:ok, role} = create.()
        role
      end)
    end

    assert {{:ok, %Role{name: ^name}}, {:error, %Ash.Error.Invalid{} = taken}} =
             in_turn(ctx.org, longer, create)

    assert Exception.message(taken) =~ "has already been taken"
  end
end
