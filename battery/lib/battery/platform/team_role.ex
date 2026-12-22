defmodule Battery.Platform.TeamRole do
  @moduledoc false
  # A grant-source row the actor context reads with authorization off.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_team_roles"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:team_id, :role_id, :scoping_business_unit_id, :valid_until]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :team_id, :uuid, allow_nil?: false, public?: true
    attribute :role_id, :uuid, allow_nil?: false, public?: true
    attribute :scoping_business_unit_id, :uuid, public?: true
    attribute :valid_until, :utc_datetime_usec, public?: true
  end
end
