defmodule AshEnterprise.Forecast.TrackRecord do
  @moduledoc """
  How one model's issued runs for one question turned out, for the person asking (ADR 0098).

  One row per model and version that has answered the spec. It has no table: the runs and
  their reviews are the record, and a row is read from them each time
  (`AshEnterprise.Forecast.Preparations.TrackRecords`).

  ## Every run is in exactly one number

  | Number | The run |
  |---|---|
  | `scored` | was reviewed, and at least one case with a probability was observed |
  | `unobserved` | was reviewed, and nobody could tell how any such case stood |
  | `not_due` | has no review, and its window is still open |
  | `unreviewed` | has no review, and its window has closed |
  | `abstained` | gave no case a probability |
  | `unreadable` | or its review, does not hold together |
  | `withheld` | holds a case the reader may not read (`AshEnterprise.Forecast.Reader`) |

  They add up to `runs`. Only a scored run says how good the model is. None of the others is
  counted as right, as wrong or as zero.

  A run that was issued again for the same cutoff by the same model and version is
  `superseded` by the newest one. It is counted there and nowhere else, or one week would
  count twice.

  ## Why a whole run is withheld

  A mean over a run that includes one hidden case gives away that case's forecast to anyone
  who can read the others. So a run with such a case adds its name to `withheld` and nothing
  to any other number. Two readers can therefore see different track records, and each is
  about the runs that reader may read in full.

  ## The numbers

    * `answered_cases` and `unanswered_cases`: the cases with a probability, and those
      without, over every run that is neither withheld nor unreadable.
    * `unobserved_cases`: cases with a probability, in a reviewed run, that nobody could
      observe. They are in no score.
    * `predicted`, `observed_rate` and `error` (the mean squared error) are means over the
      `scored_cases`. Nil when there are none.
    * `claim` is `AshEnterprise.Forecast.Claim.assess/2` over the scored runs: whether the
      nominal range has earned its percentage. `claim_label` is the only percentage that may
      be printed beside a range, and nil until it is earned; `runs_missing` is how many more
      scored runs it takes before that can be asked.
    * `issued_late` counts the scored runs that were issued after their window had closed:
      a replay over recorded history, and not a forecast anyone could have acted on.
    * `baseline` is the same record for the baseline's runs at the same cutoffs, with
      `missing` for the cutoffs it has no run at. Nil on the baseline's own row.
    * `cutoffs` lists each cutoff with the run's state and scores, and the baseline's.

  Self-service (ADR 0052): the action gives nothing of its own.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Forecast,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:for_spec]

  # A read that is refused says so: an empty list would say that nothing was ever issued.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      description "The question, the model and its version: `<spec key>:<model>:<version>`."
    end

    attribute :spec_key, :string, public?: true, allow_nil?: false
    attribute :model, :string, public?: true, allow_nil?: false
    attribute :model_version, :string, public?: true, allow_nil?: false

    attribute :baseline?, :boolean do
      public? true
      allow_nil? false
      description "Whether this is the recent-history baseline's own row."
    end

    attribute :runs, :integer, public?: true, allow_nil?: false
    attribute :scored, :integer, public?: true, allow_nil?: false
    attribute :unobserved, :integer, public?: true, allow_nil?: false
    attribute :not_due, :integer, public?: true, allow_nil?: false
    attribute :unreviewed, :integer, public?: true, allow_nil?: false
    attribute :abstained, :integer, public?: true, allow_nil?: false
    attribute :unreadable, :integer, public?: true, allow_nil?: false
    attribute :withheld, :integer, public?: true, allow_nil?: false
    attribute :superseded, :integer, public?: true, allow_nil?: false
    attribute :issued_late, :integer, public?: true, allow_nil?: false

    attribute :answered_cases, :integer, public?: true, allow_nil?: false
    attribute :unanswered_cases, :integer, public?: true, allow_nil?: false
    attribute :unobserved_cases, :integer, public?: true, allow_nil?: false
    attribute :scored_cases, :integer, public?: true, allow_nil?: false

    attribute :predicted, :float, public?: true
    attribute :observed_rate, :float, public?: true
    attribute :error, :float, public?: true

    attribute :claim, :map, public?: true, allow_nil?: false
    attribute :claim_label, :string, public?: true
    attribute :runs_missing, :integer, public?: true, allow_nil?: false

    attribute :baseline, :map, public?: true
    attribute :cutoffs, {:array, :map}, public?: true, allow_nil?: false
  end

  actions do
    read :for_spec do
      description "The track record of every model that has answered one question."

      argument :spec_key, :string do
        allow_nil? false
        public? true
      end

      prepare AshEnterprise.Forecast.Preparations.TrackRecords
      prepare build(sort: [model: :asc, model_version: :asc])
    end
  end
end
