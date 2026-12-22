defmodule AshEnterprise.Compliance.RuleTrialAcknowledgement do
  @moduledoc """
  A person's word that they have seen one flip of a rule trial: who and when.

  It belongs to the flip, and the flip to one report, so a draft measured again has none. The
  first one stands: a flip is acknowledged once, and nothing edits or withdraws it.

  `acknowledge` takes one flip. `acknowledge_batch` takes several of one report and records
  all of them or none. A flip of high severity
  (`AshEnterprise.Compliance.RuleTrialFlip.high_severity`) is refused in any batch, including
  a bulk create by code. Both are refused while the report could not be used
  (`AshEnterprise.Compliance.RuleTrial.Gate`).
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Compliance,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:acknowledge, :acknowledge_batch]

  alias AshEnterprise.Compliance.RuleTrial.{AcknowledgeBatch, Changes}
  alias AshEnterprise.Compliance.RuleTrialFlip
  alias AshEnterprise.Execution.Changes.ByAPerson

  postgres do
    table "compliance_rule_trial_acknowledgements"
    repo AshEnterprise.Repo

    references do
      reference :rule_trial_flip, on_delete: :delete
      reference :acknowledged_by, on_delete: :restrict
    end
  end

  actions do
    defaults [:read]

    create :acknowledge do
      description "Say that you have seen this flip."
      primary? true
      accept [:rule_trial_flip_id]

      change {ByAPerson, act: "acknowledge a flip"}
      change Changes.Acknowledge
    end

    action :acknowledge_batch, :integer do
      description """
      Say that you have seen these flips of one report, all of them or none. A flip of high
      severity is acknowledged on its own. Gives back how many were recorded.
      """

      transaction? true

      argument :rule_trial_flip_ids, {:array, :uuid} do
        allow_nil? false
        public? true
        constraints min_length: 1, max_length: 100
      end

      run AcknowledgeBatch
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :acknowledged_at, :utc_datetime_usec do
      allow_nil? false
      public? true
      default &DateTime.utc_now/0
    end
  end

  relationships do
    belongs_to :rule_trial_flip, RuleTrialFlip do
      allow_nil? false
      public? true
      attribute_public? true
    end

    belongs_to :acknowledged_by, AshEnterprise.Accounts.User do
      allow_nil? false
      public? true
      attribute_public? true
    end
  end

  identities do
    identity :once, [:rule_trial_flip_id], message: "this flip is already acknowledged"
  end
end
