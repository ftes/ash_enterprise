defmodule AshEnterprise.Security.UnreadableContextTest do
  @moduledoc """
  A person's context that cannot be read is not built: nobody is taken for somebody with
  fewer roles. The feature flags are the exception, since they decide no access: they count
  as off, and the context is whole without them.
  """

  # Not async: `break!/1` holds an exclusive lock on the table until the test ends.
  # Serial: `AttentionFixtures.break!/1` renames a shared table (ALTER TABLE) inside the
  # test's transaction, which locks it against every other test until this one ends.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.AttentionFixtures, only: [break!: 1, repair!: 1]
  import ExUnit.CaptureLog

  alias AshEnterprise.Accounts.{BusinessUnit, TeamMembership, User}
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Flags.Flag
  alias AshEnterprise.Security.{AccessGrant, ActorContext, RolePrivilege, UserRole}
  alias AshEnterprise.Test.DailyFixtures
  alias AshPlatform.Security.ActorContext.Unavailable

  defp table(resource), do: AshPostgres.DataLayer.Info.table(resource)

  # A member in a team with no role that reads every task, so every source is read.
  setup do
    admin = DailyFixtures.tenant!()
    %{admin: admin, person: DailyFixtures.member!(admin, "Person", [])}
  end

  for resource <- [BusinessUnit, TeamMembership, UserRole, AccessGrant, HumanTask] do
    test "#{inspect(resource)} cannot be read: no context, and the same one again after", %{
      person: person
    } do
      whole = ActorContext.build(person.user)

      break!(table(unquote(resource)))

      error = assert_raise Unavailable, fn -> ActorContext.build(person.user) end
      assert error.resource == unquote(resource)
      assert Plug.Exception.status(error) == 503

      repair!(table(unquote(resource)))
      assert ActorContext.build(person.user) == whole
    end
  end

  test "what a person's roles grant cannot be read: no context", %{admin: admin} do
    break!(table(RolePrivilege))
    assert_raise Unavailable, fn -> ActorContext.build(admin.user) end
  end

  test "a policy check that has to build the context itself decides nothing", %{admin: admin} do
    assert Ash.read!(UserRole, actor: admin.user, tenant: admin.tenant) != []

    break!(table(AccessGrant))

    error =
      assert_raise Ash.Error.Unknown, fn ->
        Ash.read!(UserRole, actor: admin.user, tenant: admin.tenant)
      end

    assert Exception.message(error) =~ inspect(Unavailable)
  end

  test "flags that cannot be read are off, and the rest is whole", %{admin: admin} do
    whole = ActorContext.build(admin.user)
    break!(table(Flag))

    {context, log} = with_log(fn -> ActorContext.build(admin.user) end)

    assert context.flags == MapSet.new()
    assert %{context | flags: whole.flags} == whole
    assert log =~ "feature flags count as off"
    assert log =~ "AshEnterprise.Flags.Flag"
  end

  test "an id nobody has is an answer; a read that did not work is not" do
    {:error, nobody} = Ash.get(User, Ash.UUID.generate(), authorize?: false)
    assert ActorContext.ensure_readable!(nobody, User) == :ok

    {:error, no_id} = Ash.get(User, "not-an-id", authorize?: false)
    assert ActorContext.ensure_readable!(no_id, User) == :ok

    break!(table(User))
    {:error, unread} = Ash.get(User, Ash.UUID.generate(), authorize?: false)
    assert_raise Unavailable, fn -> ActorContext.ensure_readable!(unread, User) end
  end
end
