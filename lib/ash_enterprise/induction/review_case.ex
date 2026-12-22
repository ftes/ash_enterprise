defmodule AshEnterprise.Induction.ReviewCase do
  @moduledoc """
  The queue of a finished walk: its recorded cases, those its candidates disagree on most
  first (ADR 0096).

  It has no table. Each row is made when it is read, from the walk
  (`AshEnterprise.Induction.Reader`) and the ranking of
  `AshEnterprise.Induction.Disagreement`, for the person asking:

    * `disagreement_entropy` is how evenly the posterior splits over the answers the
      candidates give, in nats, and `dummy_share` the part of it behind no answer: a candidate
      that could not be evaluated, or the chance that no candidate is right.
    * `posterior_summary` is that split, one entry per answer. The entry without an answer is
      the `dummy_share`.
    * `recorded` is the recorded answer, and `status` says whose it is: `:settled` when a
      person gave or reviewed it, `:open` when only a detector did.

  The order is advice on where to look. It gates nothing, it is not a probability
  (`calibrated?` is always false), and it never replaces the random audit sample. A person's
  verdict (`AshEnterprise.Induction.Verdict`) changes neither the order nor a status.

  A walk is reviewed as a whole: it is not found when the reader may not read it, and refused
  when they may not read one of its cases, because a shorter queue would pass for a complete
  one and its order would speak of the missing case.

  Self-service (ADR 0052): the actions give nothing of their own. The walk and its cases are
  read as the reader.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:queue, :most_informative]

  # A read that is refused says so. Filtered, as a read is by default, it would answer an
  # empty list, and an empty list says the walk saw no case.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "The walk and the case: `<run ref>:<case ref>`."
    end

    attribute :space, :string, public?: true, allow_nil?: false
    attribute :run_ref, :string, public?: true, allow_nil?: false

    attribute :case_ref, :uuid do
      public? true
      allow_nil? false
      description "The recorded case, a row of the space's corpus."
    end

    attribute :subject_label, :string do
      public? true
      description "Where the case was seen: a file for a law, a tool for the gate."
    end

    attribute :text, :string do
      public? true
      description "What was seen there: the line, or the command."
    end

    attribute :recorded, :string do
      public? true
      description "The recorded answer, in the space's own words."
    end

    attribute :status, :atom do
      public? true
      constraints one_of: [:open, :settled]

      description "`settled` when the recorded answer is a person's, `open` when only a detector's."
    end

    attribute :disagreement_entropy, :float do
      public? true
      description "How evenly the posterior splits over the candidates' answers, in nats."
    end

    attribute :dummy_share, :float do
      public? true
      description "The part of the posterior behind no answer."
    end

    attribute :posterior_summary, {:array, :map} do
      public? true

      constraints items: [
                    fields: [
                      answer: [type: :string],
                      share: [type: :float, allow_nil?: false],
                      candidates: [type: :integer, allow_nil?: false]
                    ]
                  ]

      description "The posterior by answer, largest share first. No `answer` is no answer."
    end

    attribute :calibrated?, :boolean do
      public? true
      default false
      description "Always false: a share orders, and is not a probability."
    end
  end

  actions do
    read :queue do
      description "The cases of one finished walk, the most disputed first. Without `run_ref`, the space's latest."

      argument :space, :string, allow_nil?: false, public?: true
      argument :run_ref, :string, public?: true

      prepare AshEnterprise.Induction.Preparations.ReviewCases
      prepare build(sort: [disagreement_entropy: :desc, case_ref: :asc])
    end

    action :most_informative, :map do
      description """
      The open case whose answer is expected to leave the least doubt between the walk's
      candidates, or why there is none.
      """

      constraints fields: [
                    case_ref: [type: :uuid],
                    expected_entropy: [type: :float],
                    current_entropy: [type: :float],
                    none_because: [
                      type: :atom,
                      constraints: [
                        one_of: [:no_open_case, :no_candidate, :no_case_tells_them_apart]
                      ]
                    ]
                  ]

      argument :space, :string, allow_nil?: false, public?: true
      argument :run_ref, :string, public?: true

      run AshEnterprise.Induction.Actions.MostInformative
    end
  end
end
