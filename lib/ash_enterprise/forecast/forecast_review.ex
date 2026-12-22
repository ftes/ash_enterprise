defmodule AshEnterprise.Forecast.ForecastReview do
  @moduledoc """
  What was later observed, attached to an issued run (ADR 0098).

  One review per run, written once the run's window has closed. It never
  rebases, rewrites or reruns the run: the run's probability is what it was,
  and the review is the record that says what happened. `outcomes` partitions
  the run's subjects into `completed`, `errored` (the process answered "no" by
  design), `failed` (the engine gave up), `cancelled` and `still_open` — a case
  that was still open at day 7 is a known negative for "reaches success
  within the horizon", not an abstention — while `not_observed` is the
  typed unknown (the case can no longer be read, so nobody can say). A
  superseded subject has no partition of its own: it is followed into the
  instance that replaced it (`AshEnterprise.Forecast.Cases`).

  `outcomes` names every case of the run, and `counts` counts them, so no person reads
  either: `AshEnterprise.Forecast.CaseForecast` gives how a case the reader may read stood,
  and `AshEnterprise.Forecast.TrackRecord` how a model's runs turned out.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Forecast,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "forecast_reviews"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:run_id], name: "forecast_reviews_run_idx", unique: true
    end
  end

  # ADR 0032: counts and digests; no record values.
  greenmask do
    keep(:outcomes, because: "instance references by subject; no record values")
    keep(:counts, because: "outcome counts; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :run_id, :uuid do
      allow_nil? false
      public? true
    end

    attribute :run_digest, :string do
      allow_nil? false
      public? true

      description "The run's digest at review time, so the pair is inseparable."
    end

    attribute :observed_at, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    attribute :window_end, :utc_datetime_usec do
      allow_nil? false
      public? true

      description "The run's as-known-at cutoff plus its horizon; a review cannot precede it."
    end

    attribute :outcomes, :map do
      allow_nil? false
      public? true
      default %{}
      filterable? false
      sortable? false

      description "Per-partition subject references: completed, errored, failed, cancelled, still_open, not_observed."
    end

    attribute :counts, :map do
      allow_nil? false
      public? true
      default %{}
      filterable? false
      sortable? false
    end

    attribute :source_ref, :string do
      allow_nil? false
      public? true
      default "ash_bpmn.process_events"
    end

    attribute :review_digest, :string do
      allow_nil? false
      public? true
    end

    create_timestamp :inserted_at
  end

  policies do
    policy action_type(:create) do
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    policy action_type(:read) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    # Any person reads these, with no grant, so nothing else bounds a call that names no
    # tenant: the review is the reader's tenant's.
    policy action_type(:read) do
      authorize_if AshEnterprise.Security.Checks.OwnTenantRow
    end
  end

  field_policies do
    field_policy [:outcomes, :counts] do
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    read :read do
      primary? true
    end

    create :record do
      accept [
        :run_id,
        :run_digest,
        :observed_at,
        :window_end,
        :outcomes,
        :counts,
        :source_ref,
        :review_digest
      ]

      validate compare(:observed_at, greater_than_or_equal_to: :window_end) do
        message "a review attaches only after the run's window has closed"
      end
    end
  end
end
