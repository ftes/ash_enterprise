defmodule AshEnterprise.Execution.MissionReading do
  @moduledoc """
  One mission as the person asking sees it: what it is for, where it stands, what it waits
  for from a person, and how many of its criteria are met, not met and not known. Computed
  (`AshEnterprise.Execution.Missions.Rows`), never stored.

  Nothing is decided here. A mission is approved and its run decided by the actions of
  `AshEnterprise.Execution.Mission` and `AshEnterprise.Execution.Run`, under their policies.

  Self-service (ADR 0052): the read gives nothing of its own. Missions and runs are read as
  the reader, with authorization on, and what they may not see is said to be hidden
  (`AshEnterprise.Execution.Missions.Board`).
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

  alias AshEnterprise.Execution.Missions.{Reading, Rows}

  # A read that is refused says so: an empty list would say that there are no missions.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :uuid do
      primary_key? true
      allow_nil? false
      public? true
      description "The mission's id."
    end

    attribute :goal, :string do
      public? true
      description "The acceptance item the mission's goal is."
    end

    attribute :standing, :atom do
      public? true
      constraints one_of: Reading.standings()
      description "Where the mission stands."
    end

    attribute :standing_text, :string do
      public? true
      description "Where the mission stands, in the reader's language."
    end

    attribute :waiting?, :boolean do
      public? true
      description "Whether it goes no further until a person does something."
    end

    attribute :waits_for, :string do
      public? true
      description "What it waits for from a person; nil when nothing."
    end

    attribute :criteria_count, :string do
      public? true

      description "How many of its criteria are met, not met, to review, out of date and not known."
    end

    attribute :agent, :string, public?: true

    attribute :approved, :utc_datetime_usec do
      public? true
      description "When a person approved it; nil when nobody did."
    end

    attribute :limits, :string do
      public? true
      description "What a run of it may spend, as it was approved."
    end

    attribute :started_at, :utc_datetime_usec do
      public? true
      description "When its newest run was started, if the reader may see the run."
    end

    attribute :defined_at, :utc_datetime_usec, public?: true

    attribute :run_id, :uuid do
      public? true
      description "Its newest run, if the reader may see it."
    end

    attribute :hidden, :string do
      public? true
      description "What of it the reader may not see, in words; nil when nothing."
    end

    attribute :hidden?, :boolean do
      public? true
      description "Whether part of it is hidden from the reader."
    end

    attribute :href, :string, public?: true
    attribute :run_href, :string, public?: true

    attribute :position, :integer do
      public? true

      description "Its place in the list it was read in, 0 the first: what waits for a person, then the newest."
    end

    attribute :more?, :boolean do
      public? true
      description "Whether there are older missions than the list holds."
    end
  end

  actions do
    read :read do
      primary? true
      description "The missions the reader may read, what waits for a person first."
      prepare {Rows, of: :missions}
    end
  end
end
