defmodule AshEnterprise.Attention.Item do
  @moduledoc """
  One thing that needs someone: what it is, how bad, in what state, and where it is decided
  (ADR 0092). Computed for the person asking (`AshEnterprise.Attention.Reading`), never
  stored.

  ## Where items come from

  | `source` | The record | Open | Other states |
  |---|---|---|---|
  | `:approval` | an approval waiting on the reader | nobody has claimed it | claimed: acknowledged |
  | `:info_request` | an approver's question to the reader | not answered | claimed: acknowledged |
  | `:question` | an agent's question to the reader | not answered | claimed: acknowledged |
  | `:resolution` | an outside call whose outcome is not known | never | always blocked, claimed or not |
  | `:task` | any other process task waiting on the reader | nobody has claimed it | claimed: acknowledged |
  | `:run` | an agent run that waits for a person, its budget or a limit | it waits | waiting for a review: blocked; paused by a person: shelved |
  | `:finding` | a compliance finding | noncompliant | not known: blocked; resolved in the last week: resolved |

  A run that waits on its own tool calls is not listed: nobody has to do anything for it, and
  the approval or the question one of them waits on is an item itself.

  ## The modes

    * `:unacked` — open and blocked: what nobody has taken. An unknown stays here even when
      someone has claimed it.
    * `:all` — everything, what was resolved lately included.
    * `:blocked` — only what cannot be told, and so cannot pass.
    * `:rectified` — resolved, and nobody has said they saw it.
    * `:shelved` — set aside by a person: the runs somebody paused. Nothing else can be set
      aside yet.

  In every mode a source that should have a part in it and could not be read is an item too.

  Self-service (ADR 0052): the action gives nothing of its own. Every source is read as the
  reader, with authorization on.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Attention,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [
      :unacked,
      :all,
      :shelved,
      :blocked,
      :rectified,
      :summary,
      :worst_open_severity
    ]

  alias AshEnterprise.Attention.{Reading, Scale}

  # A read that is refused says so. Filtered, as a read is by default, it would answer an
  # empty list, and an empty list says nothing needs anyone.
  policies do
    default_access_type :strict
  end

  @sources [:approval, :info_request, :question, :resolution, :task, :run, :finding]

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "The source and the id of the record there, such as `approval:<uuid>`."
    end

    attribute :source, :atom do
      public? true
      constraints one_of: @sources
      description "What kind of record it is."
    end

    attribute :severity, :atom do
      public? true
      constraints one_of: Scale.severities()
      description "How soon someone should look. Not a statement about evidence."
    end

    attribute :state, :atom do
      public? true
      constraints one_of: Scale.states()
    end

    attribute :title, :string, public?: true

    attribute :href, :string do
      public? true
      description "Where it is decided; nil when no page the reader may open shows it."
    end

    attribute :at, :utc_datetime_usec do
      public? true
      description "When it came to this state."
    end

    attribute :position, :integer do
      public? true
      description "Its place in the list it was read in, 0 the first."
    end

    attribute :unread?, :boolean do
      public? true
      default false
      description "The item stands for a source that could not be read."
    end

    attribute :more?, :boolean do
      public? true
      default false
      description "The item stands for what its source had beyond the bound."
    end
  end

  calculations do
    calculate :since, :string, {AshEnterprise.Platform.Calculations.LocalStamp, field: :at} do
      public? true

      description "When it came to this state, on the reader's wall clock, as the badge shows its time."
    end
  end

  actions do
    read :unacked do
      description "What nobody has taken, and what cannot be told."
      prepare {Reading, mode: :unacked}
    end

    read :all do
      primary? true
      description "Every item, what was resolved in the last week included."
      prepare {Reading, mode: :all}
    end

    read :shelved do
      description "What a person has set aside."
      prepare {Reading, mode: :shelved}
    end

    read :blocked do
      description "What cannot be told, and so cannot pass."
      prepare {Reading, mode: :blocked}
    end

    read :rectified do
      description "What was resolved in the last week and nobody has acknowledged."
      prepare {Reading, mode: :rectified}
    end

    action :summary, :map do
      description "The worst severity still active, how many items are, and what could not be read."

      constraints fields: [
                    worst: [type: :atom, constraints: [one_of: Scale.severities()]],
                    count: [type: :integer, allow_nil?: false],
                    more?: [type: :boolean, allow_nil?: false],
                    unread?: [type: :boolean, allow_nil?: false],
                    read_at: [type: :utc_datetime_usec, allow_nil?: false]
                  ]

      run fn _input, context -> {:ok, Reading.summary(context)} end
    end

    action :worst_open_severity, :atom do
      description "The worst severity still active; nil only when every source was read and none has an active item."
      constraints one_of: Scale.severities()
      allow_nil? true

      run fn _input, context -> {:ok, Reading.summary(context).worst} end
    end
  end
end
