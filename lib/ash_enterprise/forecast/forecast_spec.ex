defmodule AshEnterprise.Forecast.ForecastSpec do
  @moduledoc """
  The question a forecast answers, declared once and versioned by its key
  (ADR 0098).

  A spec names the workflow subject type, the horizon and the minimum
  evidence below which the runner must abstain rather than guess. It is a
  declaration, not a result: nothing here is a prediction, and a spec never
  changes under a run — issuing against a different question is a different
  spec.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Forecast,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "forecast_specs"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :key],
        name: "forecast_specs_tenant_key_idx",
        unique: true
    end
  end

  # ADR 0032: a question and its thresholds; no record values.
  greenmask do
    keep(:question, because: "the declared question; no record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :key, :string do
      allow_nil? false
      public? true

      description "Stable question name, e.g. \"credentialing.open_case.success_7d\"."
    end

    attribute :question, :string do
      allow_nil? false
      public? true

      description "The question in one sentence, as a person reads it."
    end

    attribute :subject_type, :string do
      allow_nil? false
      public? true

      description "The `ash_bpmn` instance subject type this question is about."
    end

    attribute :horizon_days, :integer do
      allow_nil? false
      public? true
      default 7
      constraints min: 1

      description "The fixed horizon, in days, from the as-known-at cutoff."
    end

    attribute :minimum_cases, :integer do
      allow_nil? false
      public? true
      default 20
      constraints min: 1

      description "Settled cases of the same age a probability needs; an open case with fewer gets an abstention."
    end

    attribute :status, :atom do
      allow_nil? false
      public? true
      default :active
      constraints one_of: [:active, :retired]

      description "Active specs are issued; retired ones stay for their runs' lineage."
    end

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  policies do
    policy action_type(:create) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    policy action_type([:read, :update]) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
      authorize_if AshPlatform.Security.Checks.SystemActor
    end

    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    # Any person reads these, with no grant, so nothing else bounds a call that names no
    # tenant: the spec is the reader's tenant's.
    policy action_type([:read, :update]) do
      authorize_if AshEnterprise.Security.Checks.OwnTenantRow
    end
  end

  actions do
    read :read do
      primary? true
    end

    create :declare do
      accept [:key, :question, :subject_type, :horizon_days, :minimum_cases, :status]
    end

    update :retire do
      accept []

      validate attribute_equals(:status, :active) do
        message "only an active spec can be retired"
      end

      change set_attribute(:status, :retired)
    end
  end
end
