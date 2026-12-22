defmodule Battery.Integration.PlatformBaseSeamTest do
  @moduledoc """
  Scenario — the platform base (`ash_platform`) on a real host: a record on the
  battery's base, its grant sources in Postgres, its audit in the battery's AshEvents
  log and the `ash_bpmn` engine's mark.

  Asserted here: the grant union runs in Postgres (a `:local` grant reaches one
  business unit, a `:deep` one its subtree through the `path` prefix read, a shared
  record without a role, and a person with no grant is refused); a person's authority
  stops at their tenant; a write lands one event in the host's log, under the action's
  name, with the `sensitive?` column redacted and the provenance stamped; the engine's
  mark reaches an `engine_only` action and nothing narrowed against it, a privileged
  system actor reaches neither narrowed action, and an unprivileged one reaches nothing.
  """

  use ExUnit.Case, async: false

  require Ash.Query

  alias AshPlatform.Security.ActorContext
  alias Battery.Events.EventLog

  alias Battery.Platform.{
    AccessGrant,
    BusinessUnit,
    Privilege,
    RolePrivilege,
    SystemActor,
    UserRole,
    WorkOrder
  }

  @tables ~w(battery_platform_work_orders battery_platform_access_grants
             battery_platform_user_roles battery_platform_team_roles
             battery_platform_team_memberships battery_platform_role_privileges
             battery_platform_privileges battery_platform_business_units battery_event_log)

  defmodule Person do
    @moduledoc false
    defstruct [:id, :owning_business_unit_id, :__metadata__]
  end

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(Battery.Repo, sandbox: false)
    for table <- @tables, do: Battery.Repo.query!("DELETE FROM " <> table)

    org = Ash.UUID.generate()
    other_org = Ash.UUID.generate()

    # root (a.) has a child (a.b.); a sibling root (c.) stands apart.
    [root, child, sibling] =
      for path <- ["a.", "a.b.", "c."] do
        Ash.create!(BusinessUnit, %{id: Ash.UUID.generate(), organization_id: org, path: path},
          tenant: org,
          authorize?: false
        )
      end

    %{org: org, other_org: other_org, root: root.id, child: child.id, sibling: sibling.id}
  end

  defp person(bu), do: %Person{id: Ash.UUID.generate(), owning_business_unit_id: bu}

  defp acting(user), do: ActorContext.attach(user, Battery.Platform.ActorContext.build(user))

  defp grant!(org, user, verbs, depth, scope \\ nil) do
    role_id = Ash.UUID.generate()

    for verb <- verbs do
      privilege =
        Ash.create!(Privilege, %{resource_name: inspect(WorkOrder), access_right: verb},
          authorize?: false
        )

      Ash.create!(
        RolePrivilege,
        %{role_id: role_id, depth: depth, privilege_id: privilege.id},
        tenant: org,
        authorize?: false
      )
    end

    Ash.create!(
      UserRole,
      %{user_id: user.id, role_id: role_id, scoping_business_unit_id: scope},
      tenant: org,
      authorize?: false
    )
  end

  defp order!(org, bu, attrs \\ %{}) do
    WorkOrder
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(%{title: "t", owner_id: Ash.UUID.generate(), owning_business_unit_id: bu}, attrs),
      tenant: org,
      actor: SystemActor.seed()
    )
    |> Ash.create!()
  end

  defp readable(actor, org) do
    case Ash.read(WorkOrder, actor: actor, tenant: org) do
      {:ok, rows} -> MapSet.new(rows, & &1.id)
      {:error, %Ash.Error.Forbidden{}} -> :forbidden
    end
  end

  describe "the grant union in Postgres" do
    test ":local reaches its business unit and :deep its subtree", ctx do
      in_root = order!(ctx.org, ctx.root)
      in_child = order!(ctx.org, ctx.child)
      _in_sibling = order!(ctx.org, ctx.sibling)

      local = person(ctx.root)
      grant!(ctx.org, local, [:read], :local, ctx.root)
      assert readable(acting(local), ctx.org) == MapSet.new([in_root.id])

      deep = person(ctx.root)
      grant!(ctx.org, deep, [:read], :deep, ctx.root)
      assert readable(acting(deep), ctx.org) == MapSet.new([in_root.id, in_child.id])
    end

    test "a shared record is reachable without a role; no grant reaches nothing", ctx do
      shared = order!(ctx.org, ctx.sibling)
      _other = order!(ctx.org, ctx.sibling)

      nobody = person(ctx.root)
      assert readable(acting(nobody), ctx.org) == :forbidden

      reader = person(ctx.root)

      Ash.create!(
        AccessGrant,
        %{
          principal_id: reader.id,
          resource_name: inspect(WorkOrder),
          record_id: shared.id,
          rights_mask: AshPlatform.Security.AccessRight.to_mask([:read])
        },
        tenant: ctx.org,
        authorize?: false
      )

      assert readable(acting(reader), ctx.org) == MapSet.new([shared.id])
    end

    test "a person's authority stops at their tenant", ctx do
      user = person(ctx.root)
      grant!(ctx.org, user, [:read], :global)
      order!(ctx.other_org, ctx.root)

      assert readable(acting(user), ctx.other_org) == :forbidden
    end
  end

  describe "audit into the host's log" do
    test "a write is one event, the sensitive column redacted, provenance stamped", ctx do
      user = person(ctx.root)
      grant!(ctx.org, user, [:create, :read, :write], :global)

      order =
        WorkOrder
        |> Ash.Changeset.for_create(
          :create,
          %{
            title: "pump",
            access_code: "s3cret",
            owner_id: user.id,
            owning_business_unit_id: ctx.root
          },
          tenant: ctx.org,
          actor: acting(user)
        )
        |> Ash.create!()

      assert order.created_by_id == user.id

      [event] =
        EventLog
        |> Ash.Query.filter(record_id == ^order.id)
        |> Ash.read!(authorize?: false)

      assert event.resource == WorkOrder
      assert event.action == :create
      assert event.data["title"] == "pump"
      refute event.data["access_code"] == "s3cret"
      refute inspect(event) =~ "s3cret"
    end
  end

  describe "narrowed actions across the engine's mark" do
    test "the engine reaches its own action, never a person's", ctx do
      order = order!(ctx.org, ctx.root)
      engine = [tenant: ctx.org, context: %{private: %{ash_bpmn?: true}}]

      assert {:ok, %{step: 1}} =
               order
               |> Ash.Changeset.for_update(:advance, %{step: 1}, engine)
               |> Ash.update()

      assert {:error, %Ash.Error.Forbidden{}} =
               order
               |> Ash.Changeset.for_update(:close, %{}, engine)
               |> Ash.update()
    end

    test "a privileged system actor reaches neither narrowed action", ctx do
      order = order!(ctx.org, ctx.root)

      for action <- [:advance, :close] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 order
                 |> Ash.Changeset.for_update(action, %{},
                   tenant: ctx.org,
                   actor: SystemActor.seed()
                 )
                 |> Ash.update()
      end

      assert {:ok, _} =
               order
               |> Ash.Changeset.for_update(:retitle, %{title: "u"},
                 tenant: ctx.org,
                 actor: SystemActor.seed()
               )
               |> Ash.update()
    end

    test "a person with a write grant closes; an unprivileged system actor does nothing",
         ctx do
      user = person(ctx.root)
      grant!(ctx.org, user, [:read, :write], :global)
      order = order!(ctx.org, ctx.root)

      assert {:error, %Ash.Error.Forbidden{}} =
               order
               |> Ash.Changeset.for_update(:advance, %{step: 2},
                 tenant: ctx.org,
                 actor: acting(user)
               )
               |> Ash.update()

      assert {:ok, _} =
               order
               |> Ash.Changeset.for_update(:close, %{}, tenant: ctx.org, actor: acting(user))
               |> Ash.update()

      assert readable(SystemActor.ai(), ctx.org) == :forbidden
    end
  end
end
