defmodule AshEnterprise.Execution.MissionEvent do
  @moduledoc """
  One thing that happened in a mission's newest run, as the person asking may read it. It is
  an entry of the run's trace (`AshEnterprise.Execution.Entry`) in the reader's language,
  computed for the mission a read is filtered on (`AshEnterprise.Execution.Missions.Rows`)
  and never stored. A source that could not be read is an event that says so.

  Self-service (ADR 0052), as `AshEnterprise.Execution.MissionReading` is.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:read]

  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
    end

    attribute :mission_id, :uuid, public?: true
    attribute :position, :integer, public?: true
    attribute :at, :utc_datetime_usec, public?: true

    attribute :what, :string do
      public? true
      description "What happened, in the reader's language."
    end

    attribute :status, :atom do
      public? true
      constraints one_of: AshAgent.Execution.Status.statuses()
    end

    attribute :recorded, :string do
      public? true
      description "The entry's own line, as it was recorded: structure only, never content."
    end
  end

  actions do
    read :read do
      primary? true
      description "What happened in the newest run of one mission, oldest first."
      prepare {AshEnterprise.Execution.Missions.Rows, of: :events}
    end
  end
end
