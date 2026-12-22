defmodule Battery.Platform.AccessGrant do
  @moduledoc false
  # A grant-source row the actor context reads with authorization off.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_access_grants"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:principal_id, :resource_name, :record_id, :rights_mask]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :principal_id, :uuid, allow_nil?: false, public?: true
    attribute :resource_name, :string, allow_nil?: false, public?: true
    attribute :record_id, :uuid, allow_nil?: false, public?: true
    attribute :rights_mask, :integer, default: 0, public?: true
    attribute :inherited_rights_mask, :integer, default: 0, public?: true
  end
end
