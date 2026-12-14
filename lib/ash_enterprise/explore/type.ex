defmodule AshEnterprise.Explore.Type do
  @moduledoc """
  One type the reader may explore (`AshEnterprise.Explore.types/1`): its name, the area it
  belongs to, and the address of its page. Computed for the person asking, never stored.

  It says nothing about the records: no count, and no word that a type was left out.

  Self-service (ADR 0052): the read gives nothing of its own. It lists what the reader's
  grants already let them read.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Explore,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:read]

  # A read that is refused says so, rather than answering with an empty list.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "The type's name in an address: its resource's module name."
    end

    attribute :name, :string do
      allow_nil? false
      public? true
      description "What a person calls it, in their language."
    end

    attribute :area, :string do
      allow_nil? false
      public? true
      description "The part of the application it belongs to, in their language."
    end

    attribute :href, :string do
      allow_nil? false
      public? true
      description "The page that lists its records."
    end
  end

  actions do
    read :read do
      primary? true
      description "The types the reader may read."
      prepare AshEnterprise.Explore.Preparations.ReadableTypes
    end
  end
end
