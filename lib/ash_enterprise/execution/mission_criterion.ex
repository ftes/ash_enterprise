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

  A person may review a criterion (ADR 0099): `accept` and `waive` write an
  `AshEnterprise.Execution.CriterionReview` as the person asking, which is where the right to
  review, the separation of duties and every rule are checked. `acceptable` and `waivable` only
  say whether to offer them. `counts_as` is what the criterion counts as with its review, and
  `reviewed` says who reviewed it and why, or that the review is out of date.

  Self-service (ADR 0052), as `AshEnterprise.Execution.MissionReading` is: reading a row and
  asking for a review need nothing more than being a person, and the review asked for is
  authorized on its own resource.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:read, :accept, :waive]

  alias AshEnterprise.Execution.Missions.{Reading, ReviewCriterion, Rows}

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

    attribute :counts_as, :atom do
      public? true
      constraints one_of: Reading.states() ++ [:waived]
      description "What it counts as with a person's review that holds: met, waived or its state."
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

    attribute :reviewed, :string do
      public? true

      description "Who accepted or waived it and why, or that the review is out of date, in the reader's language; nil when it has none."
    end

    attribute :acceptable, :boolean do
      public? true
      description "Whether the reader may be offered to accept it."
    end

    attribute :waivable, :boolean do
      public? true
      description "Whether the reader may be offered to waive it."
    end
  end

  actions do
    read :read do
      primary? true
      description "The criteria of one mission, in their order."
      prepare {Rows, of: :criteria}
    end

    action :accept do
      description "Accept the criterion: met, or proposed by its check and confirmed by a person."
      argument :record_id, :string, allow_nil?: false
      argument :reason, :string, constraints: [max_length: 2000]
      run {ReviewCriterion, decision: :accept}
    end

    action :waive do
      description "Waive a criterion that is not known, with a written reason. It never counts as met."
      argument :record_id, :string, allow_nil?: false
      argument :reason, :string, constraints: [max_length: 2000]
      run {ReviewCriterion, decision: :waive}
    end
  end
end
