defmodule AshEnterprise.Journeys.WorldTest do
  @moduledoc """
  The journeys' world, personas and surfaces without a browser: what
  `AshEnterprise.Journeys.World` seeds and pins, which user a persona is, and the
  surfaces a journey may name. The browser tier walks the journeys themselves
  (`test/e2e/journeys/journeys_test.exs`).

  Not async: the world seeds fixed people (`admin@example.com`), and two
  sandboxes inserting the same unique email wait on each other.
  """

  use AshEnterprise.DataCase, async: true

  require Ash.Query

  alias AshEnterprise.Accounts.{BusinessUnit, User}
  alias AshEnterprise.Bpmn.{Definition, HumanTask, Subscription, TaskCandidate}
  alias AshEnterprise.Journeys.Offboarding
  alias AshEnterprise.Journeys.Personas
  alias AshEnterprise.Journeys.Surfaces
  alias AshEnterprise.Journeys.World
  alias AshEnterprise.Security.ActorContext
  alias AshEnterpriseWeb.E2E.JourneyHost
  alias AshJourneys.Info

  @clock ~U[2026-03-02 09:00:00Z]

  defp world(overrides \\ []) do
    struct!(
      AshJourneys.Dsl.World,
      Keyword.merge(
        [
          packs: [],
          bind: [admin: {:tenant_admin, "admin"}, leaver: {:member, "dana"}],
          clock: @clock,
          timestamps: []
        ],
        overrides
      )
    )
  end

  test "the offboarding journey's world seeds its people and pins their timestamps" do
    journey = Info.journey!(Offboarding, :revoke_a_leavers_access)
    world = journey.world

    assert {:ok, %{admin: admin, leaver: leaver}} = World.seed(world, [])
    assert to_string(admin.email) == "admin@example.com"
    assert to_string(leaver.email) == "dana@example.com"
    assert leaver.lifecycle_status == :active
    assert admin.owning_business_unit_id == leaver.owning_business_unit_id

    pins = %{admin: %{created_on: 0}, leaver: %{created_on: 30 * 60}}
    assert :ok = World.pin_timestamps(%{admin: admin, leaver: leaver}, world.clock, pins)

    assert DateTime.compare(Ash.get!(User, admin.id, authorize?: false).created_on, @clock) ==
             :eq

    assert DateTime.compare(
             Ash.get!(User, leaver.id, authorize?: false).created_on,
             DateTime.add(@clock, 30, :minute)
           ) == :eq
  end

  test "a world binds exactly one administrator, and only the kinds it knows" do
    assert {:error, "a world binds exactly one" <> _} =
             World.seed(world(bind: [leaver: {:member, "dana"}]), [])

    assert {:error, "unknown bindings" <> _} =
             World.seed(world(bind: [admin: {:tenant_admin, "admin"}, x: {:robot, "r2"}]), [])

    assert {:error, "this world cannot make [\"soc2\"] live" <> _} =
             World.seed(world(packs: [:soc2]), [])

    assert {:error, "this world cannot make [\"no_such_pack\"] live" <> _} =
             World.seed(world(packs: [:no_such_pack]), [])
  end

  describe "a world with the offboarding pack" do
    setup do
      journey = Info.journey!(Offboarding, :revoke_a_leavers_access)
      {:ok, bindings} = World.seed(journey.world, [])
      tenant = Ash.get!(BusinessUnit, bindings.admin.owning_business_unit_id, authorize?: false)
      %{bindings: bindings, tenant: tenant.organization_id}
    end

    test "makes it live as its administrator: the process and recipe are published, by them",
         %{bindings: bindings, tenant: tenant} do
      assert [%{status: :published}] = by_key(Definition, "accounts.offboard_leaver", tenant)

      assert [%{status: :published} = recipe] =
               by_key(Subscription, "accounts.offboarding.user_deactivated", tenant)

      assert recipe.accountable_person_id == bindings.admin.id
    end

    test "nothing starts until a step's action records the event and the scheduled sweep runs",
         %{bindings: bindings} do
      assert :ok = JourneyHost.run_scheduled(%{bindings: bindings})

      assert {:error, "no accounts.offboard_leaver instance is about " <> _} =
               JourneyHost.task(task(bindings), %{})

      deactivate!(bindings)

      assert {:error, "no accounts.offboard_leaver instance is about " <> _} =
               JourneyHost.task(task(bindings), %{})

      assert :ok = JourneyHost.run_scheduled(%{bindings: bindings})
      assert {:ok, %{state: :waiting, instance: _}} = JourneyHost.task(task(bindings), %{})
    end

    test "the review is for an administrator, and never for the leaver",
         %{bindings: bindings, tenant: tenant} do
      deactivate!(bindings)
      :ok = JourneyHost.run_scheduled(%{bindings: bindings})
      {:ok, %{instance: instance_id}} = JourneyHost.task(task(bindings), %{})

      [review] =
        HumanTask
        |> Ash.Query.filter(instance_id == ^instance_id and node_id == "Review")
        |> Ash.read!(authorize?: false, tenant: tenant)

      candidates =
        TaskCandidate
        |> Ash.Query.filter(task_id == ^review.id)
        |> Ash.read!(authorize?: false, tenant: tenant)
        |> Enum.map(& &1.principal_id)

      assert bindings.admin.id in candidates
      refute bindings.leaver.id in candidates
    end
  end

  describe "the host's task and scheduled work" do
    test "a process the registry does not know is an error, not a missing instance" do
      {:ok, bindings} = World.seed(world(), [])

      assert {:error, "the process registry knows no process no.such.process"} =
               JourneyHost.task(%{task(bindings) | process: "no.such.process"}, %{})
    end

    test "with nothing bound that names an organization, the scheduled work refuses to run" do
      assert {:error, "no bound record names an organization to sweep"} =
               JourneyHost.run_scheduled(%{bindings: %{}})

      assert {:error, _} =
               JourneyHost.run_scheduled(%{bindings: %{ghost: %{id: Ash.UUID.generate()}}})
    end
  end

  defp task(bindings),
    do: %{process: "accounts.offboard_leaver", task: "Review", subject: bindings.leaver}

  defp deactivate!(%{admin: admin, leaver: leaver}) do
    tenant = Ash.get!(BusinessUnit, admin.owning_business_unit_id, authorize?: false)

    leaver
    |> Ash.Changeset.for_update(:deactivate, %{},
      actor:
        ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant.organization_id)),
      tenant: tenant.organization_id
    )
    |> Ash.update!()
  end

  defp by_key(resource, key, tenant) do
    resource
    |> Ash.Query.filter(key == ^key)
    |> Ash.read!(authorize?: false, tenant: tenant)
  end

  test "a persona is the user bound under its name, seeded as its role" do
    {:ok, bindings} = World.seed(world(), [])

    assert {:ok, %User{} = admin} = Personas.actor(:tenant_admin, :admin, bindings)
    assert admin.id == bindings.admin.id
    assert {:ok, _leaver} = Personas.actor(:member, :leaver, bindings)

    assert {:error, "leaver was seeded as :member, not :tenant_admin"} =
             Personas.actor(:tenant_admin, :leaver, bindings)

    assert {:error, "the world bound no ghost"} = Personas.actor(:member, :ghost, bindings)
  end

  test "a journey can name registry surfaces with a path, the launcher and the sign-in page" do
    assert %{ui: AshEnterpriseWeb.A2ui.UserUI} = Surfaces.surface(:users)
    assert Surfaces.path(:users) == "/app/users"
    assert %{ui: nil} = Surfaces.surface(:launcher)
    assert Surfaces.path(:launcher) == "/app"
    assert %{ui: nil} = Surfaces.surface(:sign_in)
    assert Surfaces.path(:sign_in) == "/sign-in"
    assert Surfaces.surface(:no_such_surface) == nil
  end
end
