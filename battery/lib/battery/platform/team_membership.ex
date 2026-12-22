defmodule Battery.Platform.TeamMembership do
  @moduledoc false
  # A grant-source row the actor context reads with authorization off.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_team_memberships"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:user_id, :team_id]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :user_id, :uuid, allow_nil?: false, public?: true
    attribute :team_id, :uuid, allow_nil?: false, public?: true
  end
end
