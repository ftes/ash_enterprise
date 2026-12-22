defmodule AshEnterprise.Platform.StarterRolesTest do
  @moduledoc """
  The starter roles as data: the platform's five, a configured module's
  recipes appended, and the seeder's `ensure_role/3` and `assign_role/3`
  over a recipe.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  alias AshEnterprise.Platform.{Seeder, StarterRoles, SystemActor}
  alias AshEnterprise.Security

  setup do
    n = System.unique_integer([:positive])
    %{organization: org, user: user} = Seeder.seed_tenant(name: "SR #{n}", unique_name: "sr-#{n}")
    %{org: org.id, user: user}
  end

  defmodule Host do
    @moduledoc false

    def recipes do
      [
        %{
          key: :host_starter,
          name: "Host starter",
          description: "A configured host's starter role.",
          grants: [{AshEnterprise.Automation.Incident, :read}]
        }
      ]
    end
  end

  test "all/0 holds the platform's five, and appends a configured module's recipes" do
    assert Enum.map(StarterRoles.recipes(), & &1.key) ==
             [:data_steward, :judgment_certifier, :qa, :on_call, :builder]

    assert StarterRoles.all() == StarterRoles.recipes()
    assert StarterRoles.by_name("Data Steward").key == :data_steward

    Application.put_env(:ash_enterprise, :starter_roles, [Host])

    assert Enum.map(StarterRoles.all(), & &1.key) ==
             [:data_steward, :judgment_certifier, :qa, :on_call, :builder, :host_starter]

    assert StarterRoles.fetch!(:host_starter).name == "Host starter"
  after
    Application.delete_env(:ash_enterprise, :starter_roles)
  end

  test "fetch!/1 raises on an unknown key" do
    assert_raise ArgumentError, ~r/no starter role :no_such_role/, fn ->
      StarterRoles.fetch!(:no_such_role)
    end
  end

  test "ensure_role/3 with a recipe creates the role with its grants, once", %{org: org} do
    recipe = %{
      key: :custom_reader,
      name: "Custom reader #{System.unique_integer([:positive])}",
      description: "A test-only starter role.",
      grants: [{AshEnterprise.Canonical.Person, :read}]
    }

    assert %{key: :custom_reader, role: :created, added: [added], dry_run?: false} =
             Seeder.ensure_role(org, recipe, dry_run?: false)

    assert added == {"AshEnterprise.Canonical.Person", :read, :basic}

    role = role_by_name(org, recipe.name)
    assert role.owning_business_unit_id

    assert role_grants(org, role) ==
             MapSet.new([{"AshEnterprise.Canonical.Person", :read, :basic}])

    # Idempotent: a second run finds the role holding its grants.
    assert %{key: :custom_reader, role: :exists, added: [], dry_run?: false} =
             Seeder.ensure_role(org, recipe, dry_run?: false)
  end

  test "assign_role/3 assigns once and returns the existing row on a second call",
       %{org: org, user: user} do
    role = role_by_name(org, StarterRoles.fetch!(:builder).name)

    row = Seeder.assign_role(user, :builder, tenant: org)
    assert %Security.UserRole{} = row
    assert row.role_id == role.id
    assert row.scoping_business_unit_id == role.owning_business_unit_id

    assert Seeder.assign_role(user, :builder, tenant: org).id == row.id
    # The role struct itself, and a scoping unit of the caller's choosing, work too.
    assert Seeder.assign_role(user, role, tenant: org).id == row.id

    assert Seeder.assign_role(user, role,
             tenant: org,
             scoping_business_unit_id: role.owning_business_unit_id
           ).id ==
             row.id
  end

  test "assign_role/3 raises when the tenant has no such role", %{org: org, user: user} do
    assert_raise ArgumentError, ~r/no role named NoSuch role/, fn ->
      Seeder.assign_role(user, "NoSuch role", tenant: org)
    end
  end

  defp ash(org), do: [actor: SystemActor.seed(), tenant: org]

  defp role_by_name(org, name) do
    Security.Role
    |> Ash.Query.filter(name == ^name)
    |> Ash.read_one!(ash(org))
  end

  defp role_grants(org, role) do
    Security.RolePrivilege
    |> Ash.Query.filter(role_id == ^role.id)
    |> Ash.Query.load(:privilege)
    |> Ash.read!(ash(org))
    |> MapSet.new(&{&1.privilege.resource_name, &1.privilege.access_right, &1.depth})
  end
end
