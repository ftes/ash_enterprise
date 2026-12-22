defmodule AshEnterprise.Forecast.ForecastRun do
  @moduledoc """
  One issued projection (ADR 0098): immutable, reopenable, and pinned.

  A run records the **as-known-at** cutoff — the information cutoff, not an
  event time — together with the model and runner versions, the judgments it
  consumed (by digest and version), and the Gate 0 split manifest it was
  evaluated under. It stores either `result` or a typed `abstention`, never
  both and never neither: an unknown is a typed answer with a reason, not a
  zero.

  There is deliberately no update action. Issuing again is a new run; a
  later observation is a `ForecastReview`, never a change here. Nothing in
  the tree reads a run to decide an outcome.

  ## What a person reads

  Any person of the organization reads which run it is: the question, the cutoff, the
  model, the digests, and an abstention with its reason. `result` names every case the run
  is about, so no person reads it, and no grant opens it:
  `AshEnterprise.Forecast.CaseForecast` gives each reader the cases they may read, and
  `cases_withheld` says whether there are others. `population` counts the cases, and is
  read only on a run that abstained, which forecast nothing for any of them.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Forecast,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "forecast_runs"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :spec_key, :as_known_at],
        name: "forecast_runs_tenant_spec_cutoff_idx"

      # The schedule makes one run per organization, spec and cutoff, however often it is asked.
      index [:organization_id, :spec_id, :as_known_at],
        name: "forecast_runs_scheduled_once_idx",
        unique: true,
        where: "scheduled"
    end
  end

  # ADR 0032: probabilities, counts and digests; no record values.
  greenmask do
    keep(:split_manifest,
      because: "the Gate 0 manifest: split names and digests; no record values"
    )

    keep(:result,
      because: "probabilities, ages, case counts and instance references; no record values"
    )

    keep(:population, because: "case counts; no record values")
    keep(:judgments, because: "question hashes and model digests; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :spec_id, :uuid do
      allow_nil? false
      public? true
    end

    attribute :spec_key, :string do
      allow_nil? false
      public? true

      description "The spec's stable key at issue time, so the lineage reads without a join."
    end

    attribute :as_known_at, :utc_datetime_usec do
      allow_nil? false
      public? true

      description "The information cutoff: only events recorded at or before this instant inform the run."
    end

    attribute :horizon_days, :integer do
      allow_nil? false
      public? true
      constraints min: 1
    end

    attribute :model, :string do
      allow_nil? false
      public? true
      default "recent_history_baseline"
    end

    attribute :model_version, :string do
      allow_nil? false
      public? true
      default "1"
    end

    attribute :runner_version, :string do
      allow_nil? false
      public? true
    end

    attribute :judgments, :map do
      allow_nil? false
      public? true
      default %{}

      description "Judgments consumed by digest and question version — never re-asked at review time."
    end

    attribute :split_manifest, :map do
      allow_nil? true
      public? true

      description "The Gate 0 split manifest the run was evaluated under, when the corpus was split."
    end

    attribute :population, :map do
      allow_nil? false
      public? true
      default %{}

      filterable? false
      sortable? false

      description "Case counts: open subjects at the cutoff, and how many of them got a probability."
    end

    attribute :result, :map do
      allow_nil? true
      public? true

      filterable? false
      sortable? false

      description "Per open subject, its age, the settled cases of that age by how each stood, and its probability or its own abstention; with the mean probability and the fewest cases behind one. Exactly one of `result`/`abstention` is set."
    end

    attribute :abstention, :atom do
      allow_nil? true
      public? true

      constraints one_of: [
                    :insufficient_history,
                    :feature_unavailable,
                    :judgment_missing,
                    :out_of_model
                  ]

      description "The typed reason there is no result; never zero, never a missing row."
    end

    attribute :abstention_reason, :string do
      allow_nil? true
      public? true
    end

    attribute :subject_scope_digest, :string do
      allow_nil? false
      public? true

      description "SHA-256 over the sorted subject ids the run is about."
    end

    attribute :run_digest, :string do
      allow_nil? false
      public? true

      description "SHA-256 over the run's pinned inputs and answer; reproduces for the same data."
    end

    attribute :scheduled, :boolean do
      allow_nil? false
      public? true
      default false

      description "Whether the weekly schedule made the run, and not a person or a replay."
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
    # tenant: the run is the reader's tenant's.
    policy action_type(:read) do
      authorize_if AshEnterprise.Security.Checks.OwnTenantRow
    end
  end

  field_policies do
    field_policy :result do
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    field_policy :population do
      authorize_if AshPlatform.Security.Checks.SystemActor
      authorize_if expr(not is_nil(abstention))
    end

    field_policy :* do
      authorize_if always()
    end
  end

  calculations do
    calculate :cases_withheld, :boolean, AshEnterprise.Forecast.Calculations.CasesWithheld do
      public? true
      description "Whether the run is about a case the reader may not read."
    end
  end

  actions do
    read :read do
      primary? true
    end

    create :issue do
      accept [
        :spec_id,
        :spec_key,
        :as_known_at,
        :horizon_days,
        :model,
        :model_version,
        :runner_version,
        :judgments,
        :split_manifest,
        :population,
        :result,
        :abstention,
        :abstention_reason,
        :subject_scope_digest,
        :run_digest,
        :scheduled
      ]

      change AshEnterprise.Forecast.ForecastRun.Changes.RequireResultOrAbstention
    end
  end
end
