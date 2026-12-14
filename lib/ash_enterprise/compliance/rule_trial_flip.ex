defmodule AshEnterprise.Compliance.RuleTrialFlip do
  @moduledoc """
  One answer that would not be the same if a measured draft were in force: a subject, a
  control, and what it was and would be (`AshEnterprise.Compliance.RuleTrial`).

  Written with its report and never edited. `kind` is one of
  `AshCompliance.RuleSet.Trial.flips/0`; `:unreproducible` is a kind of its own, because an
  answer that could not be compared is not one that stayed the same.

  `severity` is the highest one the rules themselves declare: the rules whose outcome changed,
  or every rule of the control when none can be named, as they stand in the recorded or the
  measured bundle. Nothing here grades a flip. `high_severity` is `:critical`, `:high`, or
  none, where neither bundle files a rule under the control: what nobody graded is not taken
  for harmless.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Compliance,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    # The report's own write is audited and carries the digest of its flips.
    audit?: false,
    machinery_only: [:record]

  alias AshEnterprise.Compliance.{RuleTrial, RuleTrialAcknowledgement}

  @high [:critical, :high]

  postgres do
    table "compliance_rule_trial_flips"
    repo AshEnterprise.Repo

    references do
      reference :rule_trial, on_delete: :delete
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:changed_rules, because: "rule ids with their outcomes; no record values")
  end

  actions do
    defaults [:read]

    create :record do
      description "Written by the measurement, never by a person."

      accept [
        :rule_trial_id,
        :position,
        :kind,
        :severity,
        :control_id,
        :subject_type,
        :subject_id,
        :before,
        :after,
        :changed_rules,
        :reason,
        :reason_detail,
        :evaluation_ids,
        :fact_snapshot_hash,
        :bundle_hash
      ]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :position, :integer do
      allow_nil? false
      public? true
      description "Its place in the report: by kind, then the worst severity first."
    end

    attribute :kind, :atom do
      allow_nil? false
      public? true
      constraints one_of: AshCompliance.RuleSet.Trial.flips()
    end

    attribute :severity, :atom do
      public? true
      constraints one_of: [:critical, :high, :medium, :low]

      description "The highest severity declared on the rules this is about; nil when no rule is filed under the control."
    end

    attribute :control_id, :string do
      public? true
      description "nil when the evaluation was about the whole rule set."
    end

    attribute :subject_type, :string, public?: true
    attribute :subject_id, :string, public?: true

    attribute :before, :atom do
      public? true
      constraints one_of: [:compliant, :noncompliant, :unknown]
      description "The recorded answer on this control, reproduced; nil when it was not."
    end

    attribute :after, :atom do
      public? true
      constraints one_of: [:compliant, :noncompliant, :unknown]
    end

    attribute :changed_rules, {:array, :map} do
      allow_nil? false
      public? true
      default []
      description "rule_id, before and after, for each rule whose outcome changed."
    end

    attribute :reason, :string do
      public? true

      description "Why there is nothing to compare (the code of AshCompliance.RuleSet.Trial's reason)."
    end

    attribute :reason_detail, :string, public?: true

    attribute :evaluation_ids, {:array, :uuid} do
      allow_nil? false
      public? true
      description "The recorded evaluations that asked this, the newest first."
    end

    attribute :fact_snapshot_hash, :string, public?: true
    attribute :bundle_hash, :string, public?: true
  end

  relationships do
    belongs_to :rule_trial, RuleTrial do
      allow_nil? false
      public? true
      attribute_public? true
    end

    has_one :acknowledgement, RuleTrialAcknowledgement do
      public? true
    end
  end

  identities do
    identity :unique_position, [:rule_trial_id, :position]
  end

  calculations do
    calculate :high_severity, :boolean, expr(is_nil(severity) or severity in ^@high) do
      public? true
      description "Acknowledged alone, never in a batch."
    end

    calculate :acknowledged, :boolean, expr(exists(acknowledgement, true)) do
      public? true
    end
  end
end
