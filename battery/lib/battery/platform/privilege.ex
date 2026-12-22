defmodule Battery.Platform.Privilege do
  @moduledoc false
  # A verb on a resource: the catalogue a role privilege points at. Not tenant data.
  # The battery's catalogue: writes on roles are privileged, and one resource name is
  # the platform operator's alone.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  @behaviour AshPlatform.Security.PrivilegeCatalogue

  @operator_only "Battery.Platform.OperatorLedger"

  @impl true
  def operator_only?(resource_name), do: resource_name == @operator_only

  @impl true
  def owner_only?(_resource_name), do: false

  @impl true
  def privileged_pairs,
    do:
      AshPlatform.Security.PrivilegeCatalogue.authority_pairs(
        [Battery.Platform.Role],
        [Battery.Domain]
      )

  @impl true
  def privileged?(resource_name, verb, pairs \\ privileged_pairs()),
    do: operator_only?(resource_name) or MapSet.member?(pairs, {resource_name, verb})

  postgres do
    table "battery_platform_privileges"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:resource_name, :access_right, :name]]
  end

  attributes do
    uuid_primary_key :id
    attribute :resource_name, :string, allow_nil?: false, public?: true

    attribute :access_right, AshPlatform.Security.Types.AccessRightType,
      allow_nil?: false,
      public?: true

    attribute :name, :string, public?: true
  end
end
