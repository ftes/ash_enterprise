defmodule AshEnterprise.Security.OwnTenantRowTest do
  @moduledoc """
  Three resources hold tenants' rows without an `organization_id`: the organization, its
  people and the judged facts. A tenant's administrator holds `:global` grants on each, and
  reads only that tenant's, on the page, by id, over the API and from the assistant's tool.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  @moduletag evidence: true

  alias AshEnterprise.Accounts.{Organization, User}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Security.Checks.OwnTenantRow
  alias AshEnterprise.Surfaces.Records
  alias AshEnterprise.SystemOne.Fact
  alias AshEnterprise.Test.JudgedFacts
  alias AshEnterprise.Test.Quality.BandTables
  alias AshEnterpriseWeb.A2ui.Judgments.FactsUI
  alias AshEnterpriseWeb.A2ui.UserUI

  setup do
    ours = tenant()
    theirs = tenant()
    refute ours.user.id == theirs.user.id

    %{ours: ours, theirs: theirs}
  end

  # Each tenant has an administrator of its own: the seeder moves a person it already
  # knows by email, and one administrator for both would prove nothing.
  defp tenant do
    n = System.unique_integer([:positive])

    seeded =
      AshEnterprise.Platform.Seeder.seed_tenant(
        unique_name: "own-row-#{n}",
        email: "own-row-#{n}@example.test"
      )

    id = seeded.organization.id
    context = ActorContext.build(seeded.user, tenant: id)

    %{
      tenant: id,
      unit: seeded.business_unit,
      user: seeded.user,
      admin: ActorContext.attach(seeded.user, context)
    }
  end

  defp unplaced do
    User
    |> Ash.Changeset.for_create(
      :register_with_password,
      %{
        email: "unplaced-#{System.unique_integer([:positive])}@example.com",
        password: "password1234",
        password_confirmation: "password1234"
      },
      authorize?: false
    )
    |> Ash.create!()
  end

  # Ash authorizes a call when every policy that applies does, so a policy that applies
  # where the inherited union does not would authorize on its own.
  test "the check stands beside the grant union and never in its place" do
    alias AshPlatform.Security.Checks.GrantReach

    beside =
      for domain <- Application.fetch_env!(:ash_enterprise, :ash_domains),
          resource <- Ash.Domain.Info.resources(domain),
          policies = Ash.Policy.Info.policies(resource),
          Enum.any?(policies, &names?(&1.condition, GrantReach)),
          policy <- policies,
          names?(policy.policies, OwnTenantRow),
          do: {resource, names?(policy.condition, GrantReach)}

    assert {User, true} in beside
    assert {Organization, true} in beside
    assert Enum.reject(beside, &elem(&1, 1)) == []
  end

  describe "people" do
    test "the page lists the reader's own tenant's people", %{ours: ours, theirs: theirs} do
      ids = listed(UserUI, ours)

      assert ours.user.id in ids
      refute theirs.user.id in ids
    end

    test "a deep link opens no other tenant's person", %{ours: ours, theirs: theirs} do
      assert {:ok, _} = Records.open(:users, ours.user.id, ours.admin)
      assert {:error, :not_found} = Records.open(:users, theirs.user.id, ours.admin)
    end

    test "the assistant's tool finds no other tenant's person", %{ours: ours, theirs: theirs} do
      people = mcp(ours.user, "list_users", %{"input" => %{}, "limit" => 250})

      assert people =~ ours.user.id
      refute people =~ theirs.user.id
    end

    test "nor can one be changed", %{ours: ours, theirs: theirs} do
      assert {:error, %Ash.Error.Forbidden{}} =
               theirs.user
               |> Ash.Changeset.for_update(:deactivate, %{}, actor: ours.admin)
               |> Ash.update()

      assert %{lifecycle_status: :active} = Ash.get!(User, theirs.user.id, authorize?: false)
    end

    test "a person in no unit yet is in reach, and is placed", %{ours: ours} do
      person = unplaced()
      assert person.id in listed(UserUI, ours)

      assert %{owning_business_unit_id: unit} =
               person
               |> Ash.Changeset.for_update(
                 :assign_to_business_unit,
                 %{owning_business_unit_id: ours.unit.id},
                 actor: ours.admin
               )
               |> Ash.update!()

      assert unit == ours.unit.id
    end

    test "machinery reads every tenant's", %{ours: ours, theirs: theirs} do
      for person <- [ours.user, theirs.user] do
        assert Ash.get!(User, person.id, actor: SystemActor.process())
      end
    end
  end

  describe "the organization" do
    test "a reader finds their own and no other", %{ours: ours, theirs: theirs} do
      assert [%{id: id}] = Ash.read!(Organization, actor: ours.admin)
      assert id == ours.tenant

      assert nil ==
               Ash.get!(Organization, theirs.tenant, actor: ours.admin, not_found_error?: false)

      assert Ash.get!(Organization, theirs.tenant, actor: SystemActor.system())
    end

    test "nor over GraphQL", %{ours: ours, theirs: theirs} do
      assert %{"data" => %{"getOrganization" => %{"id" => _}}} = graphql(ours.user, ours.tenant)
      assert graphql(ours.user, theirs.tenant)["data"]["getOrganization"] == nil
    end

    test "nor can it be renamed", %{ours: ours, theirs: theirs} do
      other = Ash.get!(Organization, theirs.tenant, authorize?: false)

      assert {:error, %Ash.Error.Forbidden{}} =
               other
               |> Ash.Changeset.for_update(:update, %{name: "Renamed"}, actor: ours.admin)
               |> Ash.update()
    end
  end

  describe "judged facts" do
    setup %{ours: ours, theirs: theirs} do
      table = BandTables.published!()

      %{
        our_fact: JudgedFacts.judged_fact!(table, ours.tenant).fact,
        their_fact: JudgedFacts.judged_fact!(table, theirs.tenant).fact
      }
    end

    test "the page lists the facts admitted in the reader's tenant", ctx do
      ids = listed(FactsUI, ctx.ours)

      assert ctx.our_fact.id in ids
      refute ctx.their_fact.id in ids
    end

    test "a lookup finds no other tenant's", ctx do
      opts = [actor: ctx.ours.admin, not_found_error?: false]

      assert Ash.get!(Fact, [id: ctx.our_fact.id], opts)
      assert nil == Ash.get!(Fact, [id: ctx.their_fact.id], opts)
      assert Ash.get!(Fact, [id: ctx.their_fact.id], actor: SystemActor.process())
    end

    test "a fact whose scope names the tenant is the tenant's, whatever admitted it", ctx do
      ours = scoped_fact!(%{"organization" => ctx.ours.tenant})
      theirs = scoped_fact!(%{"organization" => ctx.theirs.tenant})
      ids = listed(FactsUI, ctx.ours)

      assert ours.id in ids
      refute theirs.id in ids
    end
  end

  # Whether a policy's conditions, or its checks, include `check`.
  defp names?(checks, check) do
    checks
    |> List.wrap()
    |> Enum.any?(fn
      {module, _opts} -> module == check
      %{check_module: module} -> module == check
      _other -> false
    end)
  end

  # A fact under `scope`, whose admission nobody recorded.
  defp scoped_fact!(scope) do
    Fact
    |> Ash.Changeset.for_create(
      :materialise,
      %{
        subject: %{"type" => "commit", "id" => "scoped-#{System.unique_integer([:positive])}"},
        predicate: "standards.commit_message_imperative",
        value: true,
        holds: true,
        scope: scope,
        admission_grade: :grant,
        admission_id: Ecto.UUID.generate()
      },
      authorize?: false
    )
    |> Ash.create!()
  end

  # The ids of every row the page shows: a page with several tables keys its records by table.
  defp listed(ui, %{admin: admin, tenant: tenant}) do
    %{"updateDataModel" => %{"value" => %{"records" => records}}} =
      AshA2ui.Info.build_data_model(ui, actor: admin, tenant: tenant)

    tables = if is_map(records), do: Map.values(records), else: [records]
    for %{"id" => id} <- List.flatten(tables), do: id
  end

  defp graphql(user, id) do
    user
    |> bearer()
    |> post("/gql", %{"query" => "{ getOrganization(id: \"#{id}\") { id } }"})
    |> json_response(200)
  end

  defp mcp(user, tool, arguments) do
    %{"result" => %{"isError" => false, "content" => [%{"text" => text}]}} =
      user
      |> bearer()
      |> post("/mcp", %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => tool, "arguments" => arguments}
      })
      |> json_response(200)

    text
  end

  defp bearer(user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end
end
