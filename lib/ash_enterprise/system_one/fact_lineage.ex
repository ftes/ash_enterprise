defmodule AshEnterprise.SystemOne.FactLineage do
  @moduledoc """
  Where a fact's value came from, as the rows the facts surface lists under a
  selected fact (`AshJudgments.A2ui.Facts`, `:lineage`; S1-111). Computed,
  never stored.

  A read filtered on one `fact_id` answers the Why page's question for the
  fact's `value` (ADR 0078): the same explanation
  (`AshEnterprise.Provenance.explain/2`, through the judged-fact explainer and
  `AshJudgments.Explain`) projected into the same rows
  (`AshEnterprise.Provenance.Why`), so the facts surface, the Why page and the
  assistant's `explain` tool cannot tell three stories. The chain runs from the
  fact through its admission (the banding and its grade), the decision and the
  rules it matched, whether the band table is certified, the judgments it read
  (question and version), the instrument that answered each and the evidence
  each cites. A link that is not there is a gap row of its kind ("not
  recorded", "not yours to read", "erased"), never a blank row and never a
  pass.

  Every read the answer makes is the reader's own, with their actor and tenant,
  under each record's policies; this resource adds no grant. A read with no
  `fact_id` filter answers nothing, and the read never calls a model.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    policies?: false

  attributes do
    attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
    attribute :fact_id, :uuid, public?: true, filterable?: :simple_equality
    attribute :position, :integer, public?: true
    attribute :kind, :atom, public?: true, constraints: [one_of: [:step, :gap]]
    attribute :what, :string, public?: true
    attribute :summary, :string, public?: true
    attribute :plan, :string, public?: true
    attribute :by, :string, public?: true
    attribute :at, :string, public?: true
    attribute :from, :string, public?: true
  end

  actions do
    read :read do
      primary? true
      description "The lineage of one fact's value, one row per step or gap."
      prepare AshEnterprise.SystemOne.FactLineage.Rows
      prepare build(sort: [position: :asc])
    end
  end

  policies do
    # The rows are the reader's own reads of the chain; the resource itself
    # discloses nothing, so any person (or system actor, never `ai`) may ask.
    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
    end
  end
end
