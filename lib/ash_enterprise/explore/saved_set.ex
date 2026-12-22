defmodule AshEnterprise.Explore.SavedSet do
  @moduledoc """
  An exploration a person kept: a type, and either what they asked of it or the records it
  found. Saved from a type's page, listed on the front of Explore, and opened at
  `/app/explore?set=<id>`.

  ## What is stored, and what is not

  A **dynamic** set keeps the question: the search, the filters, the ranges and the order of
  the address it was saved from (`AshEnterprise.Explore.Question`). It is asked again each
  time, so it finds what is there then.

  A **static** set keeps the ids of the records found when it was saved, at most
  `AshEnterprise.Explore.Question.bound/0`. It shows those and no others.

  Neither keeps a value the page showed, nor a count.

  ## Read as whoever opens it

  Opening a set reads the type as the reader, in their tenant, under its own policies and
  through `AshPlatform.Security.Preparations.SecuredFieldRefs`, as any exploration does. So
  giving somebody a set gives them nothing it found: they see the records they may read, and
  no word of how many they may not. A question that asks about a column they may not ask
  about is not asked in part: without that condition it would show more than the set means,
  under the set's name.

  ## Whose it is

  User-owned and owner-only (`AshEnterprise.Security.Privilege.owner_only?/1`): saving,
  reading and forgetting one's own are self-service (ADR 0052), and no role reaches another
  person's. Another person opens one only through an explicit share
  (`AshEnterprise.Security.AccessGrant`).

  `question` is sensitive, because a search holds what somebody typed, and `member_ids` is
  neither public nor shown, because an id says that a record exists.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Explore,
    ownership: :user_owned,
    tenant?: true,
    lifecycle?: false,
    archival?: false,
    self_service: [:save, :read, :mine, :forget]

  alias AshEnterprise.Explore.{Actions, Calculations, Changes, SetKind}

  postgres do
    table "explore_saved_sets"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:owner_id, :created_on]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :title, :string do
      allow_nil? false
      public? true
      constraints max_length: 120
      description "What its owner calls it."
    end

    attribute :kind, SetKind do
      allow_nil? false
      public? true
      default :dynamic
      description "Whether it keeps the question or the records."
    end

    # Not public: a reader who may not explore it is not told its name (`type_name`).
    attribute :type, :string do
      allow_nil? false
      constraints max_length: 255
      description "The explored type, by the name an address gives it."
    end

    attribute :question, :map do
      allow_nil? false
      default %{}
      sensitive? true

      description "What was asked (dynamic): the search, filters, ranges and order of the address."
    end

    attribute :member_ids, {:array, :uuid} do
      allow_nil? false
      default []
      sensitive? true

      description "The records found when it was saved (static). Each is read again as the reader."
    end
  end

  actions do
    read :read do
      primary? true
      description "The sets the reader may open: their own, and any shared with them."
    end

    read :mine do
      description "The reader's own sets."
      filter expr(owner_id == ^actor(:id) and owner_type == :user)
    end

    create :save do
      description "Keep an exploration, for oneself."
      accept [:title, :kind]

      argument :type, :string do
        allow_nil? false
        constraints max_length: 255
      end

      argument :question, :map, default: %{}

      change set_attribute(:owner_id, actor(:id))
      change set_attribute(:owner_type, :user)
      change set_attribute(:owning_user_id, actor(:id))
      change set_attribute(:owning_business_unit_id, actor(:owning_business_unit_id))
      change Changes.KeepExploration
    end

    destroy :remove do
      description "Remove a set. Reached by `:forget`, which scopes it to one's own."
    end

    action :forget do
      description "Forget one of one's own sets: found through `:mine`, then removed."

      argument :set_id, :uuid do
        allow_nil? false
      end

      run Actions.ForgetSet
    end
  end

  calculations do
    calculate :href, :string, expr("/app/explore?set=" <> type(id, :string)) do
      public? true
      description "The page that opens it."
    end

    calculate :type_name, :string, Calculations.TypeName do
      public? true
      description "What the reader calls its type; empty when they may not explore it."
    end
  end

  # ADR 0032: how this table may leave production in a copy (greenmask.yml).
  greenmask do
    exclude_data(
      because:
        "a name and a search somebody typed, and the ids of records they were looking at: a copy needs none of it"
    )
  end
end
