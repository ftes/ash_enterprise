defmodule AshEnterpriseWeb.SurfaceDoorTest do
  @moduledoc """
  The doors' closed behaviour: a closed door with a route sends the person to
  the launcher with a flash naming who the surface is for; the model map's
  door has no route for someone it is not for and answers 404, and it opens
  only for a builder with the `ont_model_map` flag on.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.Flags
  alias AshEnterprise.Surfaces.Doors
  alias AshEnterprise.Surfaces.Surface
  alias AshEnterprise.Test.DailyFixtures

  # The model map surface the registry does not declare yet: its door, its
  # label, and the path a route would serve. Enough to ask the doors what a
  # closed one does.
  @model_map %Surface{
    key: :model_map_door_test,
    label: "Model map",
    blurb: "The model map of this build.",
    group: :processes,
    order: 40,
    path: "/app/ontology"
  }

  setup do
    # The flag the door reads is declared here, not in the catalogue: it gates
    # a surface this build does not declare yet.
    saved = Application.get_env(:ash_enterprise, AshEnterprise.Flags.Catalogue)

    saved_flags = (saved && Keyword.get(saved, :flags)) || %{}

    config =
      Keyword.put(saved || [], :flags, Map.put(saved_flags, "ont_model_map", "The model map."))

    Application.put_env(:ash_enterprise, AshEnterprise.Flags.Catalogue, config)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:ash_enterprise, AshEnterprise.Flags.Catalogue, saved),
        else: Application.delete_env(:ash_enterprise, AshEnterprise.Flags.Catalogue)
    end)

    builder = DailyFixtures.tenant!(builder?: true)
    member = DailyFixtures.member!(builder, "No builder", [])

    %{builder: builder, member: member}
  end

  describe "the model map's door" do
    test "with the flag off, no builder opens it", %{builder: builder} do
      refute Doors.open?(:model_map, builder.actor)
    end

    test "with the flag on, a builder opens it; a member without the capability does not",
         %{builder: builder, member: member} do
      turn_on!(builder)

      # A request after the flag was set builds a fresh context.
      assert Doors.open?(:model_map, DailyFixtures.actor(builder.user))
      refute Doors.open?(:model_map, DailyFixtures.actor(member.user))
    end

    test "closed, it answers :no_route, and the transport's raise is a 404" do
      assert Doors.closed(:model_map, @model_map) == :no_route

      assert %{plug_status: 404} =
               assert_raise(AshEnterpriseWeb.SurfaceDoor.Unrouted, fn ->
                 raise AshEnterpriseWeb.SurfaceDoor.Unrouted
               end)
    end
  end

  describe "a closed door with a route" do
    test "redirects to the launcher with the audience flash", %{builder: builder} do
      surface = %Surface{
        key: :surface_door_test,
        label: "Erasure scopes",
        blurb: "Erasure scopes.",
        group: :operator,
        order: 10,
        path: "/app/erasure",
        door: :operator
      }

      refute Doors.open?(:operator, builder.actor)
      assert {:redirect, "/app", message} = Doors.closed(:operator, surface)
      assert message.(surface) == "Erasure scopes is for the platform operator."
    end
  end

  defp turn_on!(actor) do
    Flags.set_flag!("ont_model_map", %{state: :on}, actor: actor.user, tenant: actor.tenant)
  end
end
