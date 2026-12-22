defmodule Battery.Platform.BusinessUnit do
  @moduledoc false
  # A grant-source row the actor context reads with authorization off.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_business_units"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:id, :organization_id, :path]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :path, :string, allow_nil?: false, public?: true
  end
end
