defmodule AshEnterprise.Process.DefinitionLoaderTest do
  @moduledoc """
  `resolve/3`: the engine asks which definition a new instance of a key runs, and the host
  answers with what `AshEnterprise.Process.Resolver` resolves. Checked straight on the
  callback and through `AshBpmn.start_instance/2`, which is how every start reaches it.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  require Ash.Query

  alias AshBpmn.Scope
  alias AshEnterprise.Bpmn.Definition
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.{Binding, DefinitionLoader, Resolver}

  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                     xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns">
    <bpmn2:process id="P" isExecutable="true">
      <bpmn2:startEvent id="S"><bpmn2:outgoing>F</bpmn2:outgoing></bpmn2:startEvent>
      <bpmn2:endEvent id="E"><bpmn2:incoming>F</bpmn2:incoming></bpmn2:endEvent>
      <bpmn2:sequenceFlow id="F" sourceRef="S" targetRef="E"/>
    </bpmn2:process>
  </bpmn2:definitions>
  """

  setup do
    platform = Seeder.seed_platform_organization()
    Resolver.forget_platform_tenant()

    %{organization: organization} =
      Seeder.seed_tenant(
        unique_name: "loader-#{System.unique_integer([:positive])}",
        email: "loader-#{System.unique_integer([:positive])}@example.com"
      )

    on_exit(&Resolver.forget_platform_tenant/0)

    %{platform: platform.id, tenant: organization.id}
  end

  defp opts(tenant), do: [actor: SystemActor.process(), tenant: tenant]

  defp publish!(key, tenant) do
    definition = Definition.create!(%{key: key, name: key, xml: @xml}, opts(tenant))

    AshEnterprise.Repo.query!(
      "UPDATE bpmn_definitions SET status = 'published' WHERE id = $1",
      [Ecto.UUID.dump!(definition.id)]
    )

    Definition
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(id == ^definition.id)
    |> Ash.read_one!(opts(tenant))
  end

  defp bind!(key, source, target, tenant) do
    Binding.bind!(
      %{
        kind: :process,
        key: key,
        source: source,
        target_id: target.id,
        bound_version: target.version
      },
      opts(tenant)
    )
  end

  defp resolve(key, tenant),
    do: DefinitionLoader.resolve(Definition, key, %Scope{tenant: tenant})

  defp start(key, tenant) do
    AshBpmn.start_instance(AshEnterprise.Bpmn,
      process: key,
      subject_type: to_string(AshEnterprise.Accounts.Organization),
      subject_id: tenant,
      execution_context: :live,
      actor: SystemActor.process(),
      tenant: tenant
    )
  end

  describe "resolve/3" do
    test "a tenant binding answers with the tenant's own definition", %{
      platform: platform,
      tenant: tenant
    } do
      _baseline = publish!("loader.forked", platform)
      own = publish!("loader.forked", tenant)
      bind!("loader.forked", :tenant, own, tenant)

      assert {:ok, resolved} = resolve("loader.forked", tenant)
      assert resolved.id == own.id
    end

    test "a platform binding answers with the pinned platform version", %{
      platform: platform,
      tenant: tenant
    } do
      v1 = publish!("loader.pinned", platform)
      _v2 = publish!("loader.pinned", platform)
      bind!("loader.pinned", :platform, v1, tenant)

      assert {:ok, resolved} = resolve("loader.pinned", tenant)
      assert resolved.id == v1.id
    end

    test "no binding answers with the platform's latest baseline", %{
      platform: platform,
      tenant: tenant
    } do
      _v1 = publish!("loader.shared", platform)
      v2 = publish!("loader.shared", platform)

      assert {:ok, resolved} = resolve("loader.shared", tenant)
      assert resolved.id == v2.id
    end

    test "a key with no binding and no baseline is left to the engine's default", %{
      tenant: tenant
    } do
      assert resolve("loader.nothing", tenant) == :default
    end

    test "a binding to a definition that is gone is an error, not the default", %{tenant: tenant} do
      bind!("loader.gone", :tenant, %{id: Ecto.UUID.generate(), version: 1}, tenant)

      assert {:error, {:definition_not_found, :process, _id}} = resolve("loader.gone", tenant)
    end
  end

  describe "a start by key" do
    test "pins the definition the loader resolved, in the platform organization", %{
      platform: platform,
      tenant: tenant
    } do
      baseline = publish!("loader.start", platform)

      assert {:ok, instance} = start("loader.start", tenant)
      assert instance.definition_id == baseline.id
      assert instance.process_key == "loader.start"
    end

    test "runs what the tenant published itself when there is no binding and no baseline", %{
      tenant: tenant
    } do
      own = publish!("loader.own", tenant)

      assert {:ok, instance} = start("loader.own", tenant)
      assert instance.definition_id == own.id
    end

    test "refuses, naming the key, when nothing is published", %{tenant: tenant} do
      assert {:error, message} = start("loader.unpublished", tenant)
      assert message =~ "loader.unpublished"
    end
  end
end
