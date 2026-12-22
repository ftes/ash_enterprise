defmodule Battery.Platform.WorkOrder do
  @moduledoc """
  A record on the battery's platform base: user-owned, tenant-scoped, audited into
  the battery's event log, with a lifecycle, an optimistic lock and the grant union.
  `close` is a person's act alone, `advance` the engine's alone.
  """

  use Battery.Platform.Resource,
    domain: Battery.Domain,
    archival?: false,
    cdm_entity: "WorkOrder",
    human_only: [:close],
    engine_only: [:advance]

  postgres do
    table "battery_platform_work_orders"
    repo Battery.Repo
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true
    attribute :access_code, :string, public?: true, sensitive?: true
    attribute :step, :integer, default: 0, public?: true
  end

  actions do
    defaults [:read, create: [:title, :access_code, :owner_id, :owning_business_unit_id]]

    update :retitle, accept: [:title]
    update :close, accept: []

    update :advance, accept: [:step]
  end
end
