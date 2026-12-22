defmodule AshEnterprise.Attention.Proposal do
  @moduledoc """
  One thing somebody or something proposed that waits for a person's decision: what it is,
  whether what it rests on has moved since, who may decide it, and the page where they do.
  Computed for the person asking (`AshEnterprise.Attention.Proposals`), never stored.

  It is a list beside `AshEnterprise.Attention.Item` and not part of it. An item needs
  someone now and counts towards the badge of every page; a proposal can wait, and nothing
  is wrong while it does.

  Nothing is decided here. A proposal is decided where its record is, by that record's own
  action and under its own policies.

  Self-service (ADR 0052): the action gives nothing of its own. Every record is read as the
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
    self_service: [:waiting]

  alias AshEnterprise.Attention.Proposals

  @kinds [
    :task,
    :question,
    :band_table,
    :match,
    :detector,
    :gate_change,
    :decision_table,
    :filter,
    :match_rules,
    :plan
  ]

  # A read that is refused says so, as an attention item's does: an empty list would say
  # that nothing waits.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "The kind and the id of the record, such as `match:<uuid>`."
    end

    attribute :kind, :atom do
      public? true
      constraints one_of: @kinds
      description "What is proposed."
    end

    attribute :title, :string, public?: true

    attribute :standing, :atom do
      public? true
      constraints one_of: [:current, :stale, :unknown, :on_decision]

      description "Whether what it rests on is as it was: `:on_decision` when the decision itself checks it, " <>
                    "`:unknown` when the reader cannot be told, nil when it rests on nothing that moves."
    end

    attribute :decide, :atom do
      public? true
      constraints one_of: [:you, :depends_on_record, :others]

      description "Whether the reader's own grants let them decide it. The record's own policy has the last word."
    end

    attribute :posture, :atom do
      public? true
      constraints one_of: AshAgent.Approval.Posture.postures()
      description "How the organization decides approvals now, on an approval; nil on the rest."
    end

    attribute :basis, :string do
      public? true
      description "What it rests on or would change, in a line: a score, a count, a measure."
    end

    attribute :href, :string do
      public? true
      description "Where it is decided; nil when no page the reader may open shows it."
    end

    attribute :at, :utc_datetime_usec do
      public? true
      description "When it was proposed."
    end

    attribute :position, :integer do
      public? true
      description "Its place in the list it was read in, 0 the first."
    end

    attribute :notice, :atom do
      public? true
      constraints one_of: [:unread, :more]

      description "The row stands for records that could not be read, or for those beyond the bound."
    end
  end

  actions do
    read :waiting do
      primary? true
      description "The proposals that wait for a decision and the reader may read, oldest first."
      prepare Proposals
    end
  end
end
