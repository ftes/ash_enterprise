defmodule AshEnterprise.Induction.CandidateOutcome do
  @moduledoc """
  What each candidate of a finished walk says about each of its cases: one row per cell of
  the matrix of candidates by cases (ADR 0096).

  It has no table. `matrix` gives the candidates the posterior is over, best first, by the
  cases asked for. A cell holds facts and no word for how to draw them:

    * `text` is the candidate's answer, nil when it gave none, and `recorded` the recorded one.
    * `state` is how the two stand. `:agrees` and `:contradicts` are said of a settled case
      only. On an open case an answer is `:proposed`, whatever a detector recorded. No answer
      is `:unknown`, and is neither.
    * `refuted` says that a refutation by this very case is recorded for the candidate.
    * `candidate_refuted` and `filed` are about the candidate: whether any refutation is
      recorded for it, and how its proposal stands, as far as the reader may read proposals.
    * `assurance` lists what stands behind the cell: the candidate was run on the case
      (`:evaluated`), an answer is recorded (`:recorded`), a person gave or reviewed it
      (`:settled`), a person confirmed the candidate (`:confirmed`).
    * `receipt` names the records the cell comes from.

  A refutation is search memory, written by machinery. It removes no candidate from here.

  The walk is given as a whole or not at all, as for `AshEnterprise.Induction.ReviewCase`.
  Self-service (ADR 0052): everything is read as the reader.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:matrix]

  # As on `ReviewCase`: a refused read says so.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "`<run ref>:<candidate key>:<case ref>`."
    end

    attribute :space, :string, public?: true, allow_nil?: false
    attribute :run_ref, :string, public?: true, allow_nil?: false

    attribute :candidate_key, :string do
      public? true
      allow_nil? false
      description "The candidate's content digest."
    end

    attribute :candidate_label, :string do
      public? true
      description "The candidate in a few words: a pattern, or how many rules a table has."
    end

    attribute :rank, :integer do
      public? true
      constraints min: 1
      description "The candidate's place in the walk, 1 the best."
    end

    attribute :share, :float do
      public? true
      description "The candidate's share of the posterior. It orders, and is not a probability."
    end

    attribute :candidate_refuted, :boolean do
      public? true
      description "Whether a refutation is recorded for the candidate, by any case."
    end

    attribute :filed, :atom do
      public? true
      constraints one_of: [:proposed, :confirmed, :rejected]

      description "How the candidate's proposal stands; nil when there is none the reader may read."
    end

    attribute :case_ref, :uuid, public?: true, allow_nil?: false
    attribute :case_label, :string, public?: true

    attribute :text, :string do
      public? true
      description "The candidate's answer for the case; nil when it gave none."
    end

    attribute :recorded, :string do
      public? true
      description "The recorded answer."
    end

    attribute :state, :atom do
      public? true
      constraints one_of: [:agrees, :contradicts, :proposed, :unknown]
      description "How the candidate's answer stands to the recorded one."
    end

    attribute :refuted, :boolean do
      public? true
      description "Whether this case is recorded as refuting the candidate."
    end

    attribute :assurance, {:array, :atom} do
      public? true
      constraints items: [one_of: [:evaluated, :recorded, :settled, :confirmed]]
      description "What stands behind the cell."
    end

    attribute :receipt, :map do
      public? true

      constraints fields: [
                    result_digest: [type: :string],
                    case_digest: [type: :string],
                    recorded_run: [type: :string],
                    refutation_ids: [
                      type: {:array, :uuid},
                      allow_nil?: false
                    ]
                  ]

      description "The records the cell comes from: the walk's result, the case, the run that recorded it and the refutations."
    end
  end

  actions do
    read :matrix do
      description "The candidates of one finished walk by its cases. Without `run_ref`, the space's latest walk; without `case_refs`, every case."

      argument :space, :string, allow_nil?: false, public?: true
      argument :run_ref, :string, public?: true
      argument :case_refs, {:array, :uuid}, public?: true

      prepare AshEnterprise.Induction.Preparations.CandidateOutcomes
      prepare build(sort: [rank: :asc, case_ref: :asc])
    end
  end
end
