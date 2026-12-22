defmodule Battery.Platform.Role do
  @moduledoc false
  # A role: what a role privilege grants to, and the name a privileged grant's stamp
  # carries for the reviewer.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_roles"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:name]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :name, :string, allow_nil?: false, public?: true
  end
end
