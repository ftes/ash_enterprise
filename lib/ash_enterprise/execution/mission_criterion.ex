defmodule AshEnterprise.Execution.MissionCriterion do
  @moduledoc """
  One acceptance criterion of a mission as the person asking sees it: its wording, what is
  known of it, and either in `found` what the check found or in `why` why that is not known.
  Computed for the mission a read is filtered on (`AshEnterprise.Execution.Missions.Rows`),
  never stored.

  `mark` and `met?` say it without words: a criterion is met or not met only where `met?` is
  true or false, and everything else is nil, with its reason in `why` (or, where a person is to
  decide, what the check proposes in `found`)
  (`AshEnterprise.Execution.Missions.Reading`).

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

  alias AshEnterprise.Execution.Missions.{Reading, Rows}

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

    attribute :criterion, :string do
      public? true
      description "The criterion's id in the mission."
    end

    attribute :position, :integer, public?: true
    attribute :wording, :string, public?: true

    attribute :state, :atom do
      public? true
      constraints one_of: Reading.states()
      description "What is known of it."
    end

    attribute :mark, :atom do
      public? true
      constraints one_of: [:admitted, :proposed, :stale, :unknown, :none]
      description "How far that can be relied on."
    end

    attribute :met?, :boolean do
      public? true
      description "Whether it is met; nil when that is not known."
    end

    attribute :why, :string do
      public? true
      description "Why its verdict is not known, in the reader's language; nil when it is known."
    end

    attribute :found, :string do
      public? true

      description "What the check found of it, in the reader's language; nil when that is not known."
    end

    attribute :check, :string do
      public? true
      description "How it is checked, in the reader's language."
    end
  end

  actions do
    read :read do
      primary? true
      description "The criteria of one mission, in their order."
      prepare {Rows, of: :criteria}
    end
  end
end
