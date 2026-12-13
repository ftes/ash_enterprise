defmodule AshEnterprise.Forecast.CaseForecast do
  @moduledoc """
  What an issued run says about one open case, for the person asking (ADR 0098).

  One row per case that was open at the run's cutoff and that the reader may read
  (`AshEnterprise.Forecast.Reader`). It has no table: each row is read from the run that was
  issued (`AshEnterprise.Forecast.StoredAnswer`) and nothing in it is worked out again, so a
  run is reopened as it was.

    * `settled` is the evidence: the past cases that were still open at this case's age, by
      how each stood one horizon later, `settled_cases` in all. It counts cases of the whole
      organization and names none.
    * Exactly one of `probability` and `abstention` is set. An abstention is an answer, with
      its reason, and never a zero.
    * `observed` is what the run's review says of the case once the window has closed, and
      `:not_observed` when nobody could tell. It is nil while there is no review, or none
      that can be read.

  A run with a case the reader may not read gives the other rows and says so:
  `ForecastRun.cases_withheld`. A run that abstained as a whole has no rows; its own
  `abstention` is the answer. A run that is not the reader's is not found, and a run whose
  stored answer does not hold together is an error, because a shorter list would pass for a
  complete one.

  Self-service (ADR 0052): the action gives nothing of its own. The run, the cases and what
  they are about are all read as the reader.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Forecast,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:for_run]

  alias AshEnterprise.Forecast.StoredAnswer

  # A read that is refused says so. Filtered, as a read is by default, it would answer an
  # empty list, and an empty list says the run is about no case.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "The run and the case: `<run id>:<instance id>`."
    end

    attribute :run_id, :uuid, public?: true, allow_nil?: false

    attribute :instance_id, :uuid do
      public? true
      allow_nil? false
      description "The process instance that is the case."
    end

    attribute :subject_type, :string do
      public? true
      description "The kind of record the case is about, as the engine stores it."
    end

    attribute :subject_id, :uuid, public?: true

    attribute :age_days, :float do
      public? true
      description "How long the case had been open at the cutoff."
    end

    attribute :settled, :map do
      public? true

      constraints fields:
                    Enum.map(
                      StoredAnswer.standings(),
                      &{&1, [type: :integer, allow_nil?: false, constraints: [min: 0]]}
                    )

      description "The settled cases of that age, by how each stood one horizon later."
    end

    attribute :settled_cases, :integer do
      public? true
      description "How many settled cases of that age there were."
    end

    attribute :unknown, :integer do
      public? true
      description "Cases of that age whose end cannot be read. In none of the counts."
    end

    attribute :probability, :float do
      public? true
      description "The probability that was issued; nil when the case got an abstention."
    end

    attribute :abstention, :atom do
      public? true
      constraints one_of: StoredAnswer.abstentions()
      description "Why the case got no probability."
    end

    attribute :observed, :atom do
      public? true
      constraints one_of: StoredAnswer.observations()
      description "How the case stood when the window closed, from the run's review."
    end
  end

  actions do
    read :for_run do
      description "The cases of one issued run that the reader may read, oldest first."

      argument :run_id, :uuid do
        allow_nil? false
        public? true
      end

      prepare AshEnterprise.Forecast.Preparations.CaseForecasts
      prepare build(sort: [age_days: :desc, id: :asc])
    end
  end
end
