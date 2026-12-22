defmodule AshEnterpriseWeb.BuilderRecipeLiveTest do
  @moduledoc """
  The builder recipe: a role over grants, never a role-name check.

  A person holding the builder capability grant opens `/app/explorer` and sees
  the launcher's Builders view; a person without it (an Administrator included)
  is redirected from the route and sees an empty Builders view. A system or
  agent actor and an automation principal get nothing, a context built for
  another tenant gets nothing, and removing the grant removes access with no
  code change.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  require Ash.Query

  import Phoenix.LiveViewTest
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}
  alias AshEnterprise.Security
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces

  defp sign_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # A person holding the recipe: every `{resource, verb}` in
  # `AshEnterprise.Platform.StarterRoles.fetch!(:builder).grants`, each at `:global`,
  # on a role of their own.
  defp builder!(admin) do
    name = "Builder #{System.unique_integer([:positive])}"

    grants =
      Enum.map(
        AshEnterprise.Platform.StarterRoles.fetch!(:builder).grants,
        &Tuple.insert_at(&1, tuple_size(&1), :global)
      )

    admin |> member!(name, grants) |> Map.put(:role_name, name)
  end

  describe "the builder capability" do
    test "is a grant: the grant makes a builder, the role's name does not" do
      ctx = tenant!()

      # The Administrator holds every grant except the capability and is not a
      # builder. A role named "Builder" holding no grant is not one either.
      refute ActorContext.builder?(ctx.actor)

      # A role whose name says Builder, and which even holds a builder
      # catalogue grant, is not a builder without the capability grant.
      named =
        member!(ctx, "Builder #{System.unique_integer([:positive])}", [
          {AshEnterprise.Bpmn.Definition, :read, :global}
        ])

      refute ActorContext.builder?(named.actor)

      holder = builder!(ctx)
      assert ActorContext.builder?(holder.actor)
    end

    test "a system actor, an agent and an automation principal get nothing" do
      refute ActorContext.builder?(SystemActor.seed())
      refute ActorContext.builder?(SystemActor.ai())
      refute ActorContext.builder?(%AutomationPrincipal{name: :recipe_runner})
      refute ActorContext.builder?(nil)
    end

    test "an actor built for another tenant gets nothing" do
      admin = tenant!()
      other = tenant!()
      builder = builder!(admin)

      assert ActorContext.builder?(builder.actor)
      refute ActorContext.builder?(ActorContext.build(builder.user, tenant: other.tenant))
    end

    test "removing the grant removes access without any code change" do
      ctx = tenant!()
      holder = builder!(ctx)
      assert ActorContext.builder?(holder.actor)

      role_name = holder.role_name

      role =
        Security.Role
        |> Ash.Query.filter(name == ^role_name)
        |> Ash.read_one!(actor: SystemActor.seed(), tenant: ctx.tenant)

      capability = Security.Privilege.builder_capability()

      privilege =
        Security.Privilege
        |> Ash.Query.filter(resource_name == ^capability)
        |> Ash.read_one!(actor: SystemActor.seed())

      grant =
        Security.RolePrivilege
        |> Ash.Query.filter(role_id == ^role.id and privilege_id == ^privilege.id)
        |> Ash.read_one!(actor: SystemActor.seed(), tenant: ctx.tenant)

      Ash.destroy!(grant, actor: SystemActor.seed(), tenant: ctx.tenant)

      refute ActorContext.builder?(ActorContext.build(holder.user))
    end
  end

  describe "the explorer route" do
    test "a builder opens it; a person without the recipe is redirected" do
      ctx = tenant!()
      builder = builder!(ctx)

      assert {:ok, _view, _html} = live(sign_in(build_conn(), builder.user), ~p"/app/explorer")

      assert {:error, {:redirect, %{to: "/app"}}} =
               live(build_conn() |> sign_in(ctx.user), ~p"/app/explorer")
    end
  end

  describe "the launcher's Builders view" do
    test "lists the builder surfaces for a builder" do
      ctx = tenant!()
      builder = builder!(ctx)

      {:ok, view, _html} = live(sign_in(build_conn(), builder.user), ~p"/app?for=builder")

      assert has_element?(view, "#launch-processes")
      assert has_element?(view, "#launch-decisions")
      assert has_element?(view, "#launch-triggers")
    end

    test "is empty for a person without the recipe" do
      ctx = tenant!()

      {:ok, view, _html} = live(build_conn() |> sign_in(ctx.user), ~p"/app?for=builder")

      refute has_element?(view, "#launch-processes")
      refute has_element?(view, "#launch-decisions")
      refute has_element?(view, "#launch-triggers")
      refute has_element?(view, "#launch-group-process #launch-processes")
    end

    test "the builder door is a grant, so the surface is not open without it" do
      ctx = tenant!()
      builder = builder!(ctx)
      explorer = Surfaces.fetch!(:explorer)

      refute Surfaces.open?(explorer, ctx.actor)
      assert Surfaces.open?(explorer, builder.actor)
    end
  end
end
