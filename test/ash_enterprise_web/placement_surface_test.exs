defmodule AshEnterpriseWeb.PlacementSurfaceTest do
  @moduledoc """
  The page the platform operator places people from (`AshEnterpriseWeb.A2ui.PlacementUI`):
  who is listed and since when, the units offered, what placing does, and that nobody else
  has the page, its menu entry, the people or the units.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1, member!: 3]
  import Phoenix.LiveViewTest

  alias AshEnterprise.Accounts.{BusinessUnit, PlacementUnit, User}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterpriseWeb.A2ui.PlacementUI

  setup do
    %{operator: tenant!(operator?: true), clinic: tenant!(), waiting: registered!()}
  end

  defp registered! do
    User
    |> Ash.Changeset.for_create(
      :register_with_password,
      %{
        email: "waiting-#{System.unique_integer([:positive])}@example.com",
        password: "password1234",
        password_confirmation: "password1234"
      },
      authorize?: false
    )
    |> Ash.create!()
  end

  defp unit!(tenant, name, parent, attrs \\ %{}) do
    BusinessUnit
    |> Ash.Changeset.for_create(:create, %{name: name, parent_business_unit_id: parent},
      actor: SystemActor.seed(),
      tenant: tenant
    )
    |> Ash.Changeset.force_change_attributes(attrs)
    |> Ash.create!()
  end

  defp move!(person, unit_id, actor) do
    person
    |> Ash.Changeset.for_update(
      :assign_to_business_unit,
      %{owning_business_unit_id: unit_id},
      actor: actor
    )
    |> Ash.update!()
  end

  defp person(id), do: Ash.get!(User, id, authorize?: false, load: [:waiting_since])

  defp rows(person) do
    %{"updateDataModel" => %{"value" => value}} =
      AshA2ui.Info.build_data_model(PlacementUI, opts(person))

    value["records"]
  end

  defp opts(person), do: [actor: person.actor, tenant: person.tenant]

  defp act(person, name, context) do
    context =
      Map.merge(%{"action" => "assign_to_business_unit", "component" => "table"}, context)

    AshA2ui.ActionHandler.handle(
      PlacementUI,
      AshEnterprise.A2uiMessage.ash_action(PlacementUI, name, context),
      opts(person)
    )
  end

  defp place(person, waiting, unit_id) do
    act(person, "invoke", %{
      "recordId" => waiting.id,
      "values" => %{"owning_business_unit_id" => unit_id}
    })
  end

  defp labels(person),
    do: PlacementUnit |> Ash.read!(opts(person)) |> Map.new(&{&1.id, &1.label})

  defp sign_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  describe "who is listed" do
    test "the active people in no unit, the longest wait first", ctx do
      %{operator: operator, clinic: clinic, waiting: waiting} = ctx
      second = registered!()
      gone = registered!()

      gone
      |> Ash.Changeset.for_update(:deactivate, %{}, actor: operator.actor)
      |> Ash.update!()

      ids = operator |> rows() |> Enum.map(& &1["id"])
      assert Enum.filter(ids, &(&1 in [waiting.id, second.id])) == [waiting.id, second.id]
      refute gone.id in ids
      refute clinic.user.id in ids
      refute operator.user.id in ids
    end

    test "somebody who registered waits since then", %{waiting: waiting} do
      assert %{unplaced_on: nil, waiting_since: since} = person(waiting.id)
      assert DateTime.compare(since, person(waiting.id).created_on) == :eq
    end

    test "somebody taken out of their unit waits since that, until they are placed", ctx do
      %{operator: operator, clinic: clinic, waiting: waiting} = ctx
      unit = clinic.user.owning_business_unit_id

      placed = move!(waiting, unit, operator.actor)
      assert placed.unplaced_on == nil

      out = move!(placed, nil, clinic.actor)
      since = person(out.id).waiting_since
      assert DateTime.after?(since, person(out.id).created_on)

      # Waiting longer does not start the wait again.
      still = move!(out, nil, operator.actor)
      assert DateTime.compare(person(still.id).waiting_since, since) == :eq

      assert %{unplaced_on: nil} = move!(still, unit, operator.actor)
    end
  end

  describe "the units offered" do
    test "are every organization's, each named from its organization down", ctx do
      %{operator: operator, clinic: clinic} = ctx
      root = clinic.user.owning_business_unit_id
      nursing = unit!(clinic.tenant, "Nursing", root)
      night = unit!(clinic.tenant, "Night shift", nursing.id)
      other = unit!(operator.tenant, "Nursing", operator.user.owning_business_unit_id)

      labels = labels(operator)
      assert labels[root] == clinic.organization.name
      assert labels[night.id] == "#{clinic.organization.name} / Nursing / Night shift"
      assert labels[other.id] == "#{operator.organization.name} / Nursing"
    end

    test "leave out a disabled unit, an inactive one and an inactive organization's", ctx do
      %{operator: operator, clinic: clinic} = ctx
      root = clinic.user.owning_business_unit_id
      disabled = unit!(clinic.tenant, "Closed", root, %{is_disabled: true})
      inactive = unit!(clinic.tenant, "Old", root)

      inactive
      |> Ash.Changeset.for_update(:deactivate, %{}, actor: SystemActor.seed())
      |> Ash.update!()

      dormant = tenant!()

      dormant.organization
      |> Ash.Changeset.for_update(:deactivate, %{}, actor: SystemActor.seed())
      |> Ash.update!()

      labels = labels(operator)
      assert Map.has_key?(labels, root)
      refute Map.has_key?(labels, disabled.id)
      refute Map.has_key?(labels, inactive.id)
      refute Map.has_key?(labels, dormant.user.owning_business_unit_id)
    end

    test "are found by the organization's name", ctx do
      %{operator: operator, clinic: clinic, waiting: waiting} = ctx
      assert {:ok, messages} = act(operator, "prompt", %{"recordId" => waiting.id})
      assert inspect(messages) =~ "owning_business_unit_id"

      assert [%{id: id}] =
               PlacementUnit
               |> Ash.Query.filter_input(%{label: %{eq: clinic.organization.name}})
               |> Ash.read!(opts(operator))

      assert id == clinic.user.owning_business_unit_id
    end
  end

  test "the operator places somebody, who is then that organization's and off the list", ctx do
    %{operator: operator, clinic: clinic, waiting: waiting} = ctx
    unit = clinic.user.owning_business_unit_id

    assert {:ok, _messages} = place(operator, waiting, unit)

    assert %{owning_business_unit_id: ^unit} = placed = person(waiting.id)
    assert ActorContext.build(placed).organization_id == clinic.tenant
    refute waiting.id in Enum.map(rows(operator), & &1["id"])
    assert Ash.get!(User, waiting.id, actor: clinic.actor)
  end

  describe "nobody else" do
    test "has the page or its menu entry", %{conn: conn} = ctx do
      %{operator: operator, clinic: clinic, waiting: waiting} = ctx
      surface = Enum.find(Surfaces.all(), &(&1.key == :placement))
      assert surface.door == :platform_operator

      {:ok, view, _html} = live(sign_in(conn, operator.user), "/app/placement")
      assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
      assert JSON.encode!(messages) =~ to_string(waiting.email)
      render_async(view, 5_000)

      assert {:error, {:redirect, %{to: "/app"}}} =
               live(sign_in(build_conn(), clinic.user), "/app/placement")

      assert Surfaces.open?(surface, operator.actor)

      # Reading erasure scopes opens the other operator pages. It does not make an operator.
      reader =
        member!(clinic, "Reads scopes", [{AshEnterprise.Erasure.Scope, :read, :global}])

      for actor <- [clinic.actor, reader.actor, SystemActor.system(), nil],
          do: refute(Surfaces.open?(surface, actor))
    end

    test "is told of the people or the units, or places anybody", ctx do
      %{clinic: clinic, waiting: waiting} = ctx
      unit = clinic.user.owning_business_unit_id

      # The page cannot even be built for them, and the people are not in what they read.
      assert_raise Ash.Error.Forbidden, fn -> rows(clinic) end
      assert User |> Ash.Query.for_read(:unplaced, %{}, opts(clinic)) |> Ash.read!() == []
      assert {:error, %Ash.Error.Forbidden{}} = Ash.read(PlacementUnit, opts(clinic))
      assert {:error, %Ash.Error.Forbidden{}} = Ash.read(PlacementUnit, [])

      assert {:error, _messages} = act(clinic, "prompt", %{"recordId" => waiting.id})
      assert {:error, _messages} = place(clinic, waiting, unit)
      assert %{owning_business_unit_id: nil} = person(waiting.id)
    end
  end
end
