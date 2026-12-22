# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshEnterprise.Ontology.ModelMapGateTest do
  @moduledoc """
  The model map's gate at the route (`/app/ontology`, ADR 0081): a builder with
  the `ont_model_map` flag on sees the map; a person without the builder
  capability — and any person with the flag off — gets no route at all
  (`AshEnterpriseWeb.SurfaceDoor.Unrouted`, the 404), and the launcher's
  Builders view lists the map only for a builder with the flag on. The gate is
  `ActorContext.builder?/1` — the recipe over grants, never a role name or a
  tag — behind the flag.

  SYNTHETIC data only: the page reads the generated overlay, no rows.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Flags
  alias AshEnterprise.Platform.StarterRoles

  defp sign_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # The landed recipe, at `:global`, on a role of the person's own — the same
  # shape `BuilderRecipeLiveTest` builds.
  defp builder!(admin) do
    name = "Builder #{System.unique_integer([:positive])}"

    grants =
      Enum.map(
        StarterRoles.fetch!(:builder).grants,
        &Tuple.insert_at(&1, tuple_size(&1), :global)
      )

    admin |> member!(name, grants) |> Map.put(:role_name, name)
  end

  defp turn_on(admin),
    do: Flags.set_flag!("ont_model_map", %{state: :on}, actor: admin.actor, tenant: admin.tenant)

  test "a builder with the flag on sees the map" do
    ctx = tenant!()
    turn_on(ctx)
    builder = builder!(ctx)

    conn = sign_in(build_conn(), builder.user)
    assert {:ok, view, html} = live(conn, "/app/ontology")

    # The page shell and the surface's bootstrap go out; the table's rows load
    # over the wire (the overlay rows themselves are the package's tests').
    assert html =~ "Model map"
    assert html =~ "ash-a2ui-surface"
    assert_push_event(view, "a2ui:messages", %{messages: _bootstrap}, 5_000)
  end

  test "the flag off is no route, even for a builder" do
    ctx = tenant!()
    builder = builder!(ctx)

    conn = sign_in(build_conn(), builder.user)
    assert_raise AshEnterpriseWeb.SurfaceDoor.Unrouted, fn -> live(conn, "/app/ontology") end
  end

  test "a non-builder with the flag on gets no route" do
    ctx = tenant!()
    turn_on(ctx)
    plain = member!(ctx, "Not a builder #{System.unique_integer([:positive])}", [])

    conn = sign_in(build_conn(), plain.user)
    assert_raise AshEnterpriseWeb.SurfaceDoor.Unrouted, fn -> live(conn, "/app/ontology") end
  end

  test "an administrator is not a builder: no route" do
    ctx = tenant!()
    turn_on(ctx)

    conn = sign_in(build_conn(), ctx.user)
    assert_raise AshEnterpriseWeb.SurfaceDoor.Unrouted, fn -> live(conn, "/app/ontology") end
  end

  test "the launcher's Builders view lists the map for a builder with the flag on" do
    ctx = tenant!()
    turn_on(ctx)
    builder = builder!(ctx)

    {:ok, view, _html} = live(sign_in(build_conn(), builder.user), ~p"/app?for=builder")
    assert has_element?(view, "#launch-ontology")
  end

  test "the launcher's Builders view lists no map without the flag on" do
    ctx = tenant!()
    builder = builder!(ctx)

    {:ok, view, _html} = live(sign_in(build_conn(), builder.user), ~p"/app?for=builder")
    refute has_element?(view, "#launch-ontology")
  end

  test "the launcher's Builders view lists no map for a person without the recipe" do
    ctx = tenant!()
    turn_on(ctx)

    {:ok, view, _html} = live(sign_in(build_conn(), ctx.user), ~p"/app?for=builder")
    refute has_element?(view, "#launch-ontology")
  end
end
