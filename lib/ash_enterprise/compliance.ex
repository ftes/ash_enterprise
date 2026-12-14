defmodule AshEnterprise.Compliance do
  @moduledoc """
  The compliance domain: the `ash_compliance` control plane and data plane,
  surfaced into this application.

  ## What lives here

  * `AshEnterprise.Compliance.EventLog` — the compliance event log the
    projector drains. Deliberately **not** `AshEnterprise.Audit.EventLog`:
    the audit trail's schema is owned by the tamper-evident chain (ADR 0002),
    and the projector engine's drain selects its wake-up columns by name. The
    central trail still records every platform write; this log carries the
    compliance fact payload a KYC evaluation consumes.
  * `AshEnterprise.Compliance.KycRules` — the KYC rule set (`use AshRules`),
    compiled to revisions through `AshEnterprise.Compliance.Seeds`.
  * `AshEnterprise.Compliance.Projector` — the finding projector.
  * `AshEnterprise.Compliance.PolicyAcknowledgement` — a person's acknowledgement of the
    current policies as compliance events, which
    `AshEnterprise.Compliance.PolicyAcknowledgementProjector` folds into findings for
    CC1.1, CC2.2 and CC5.3 under its own rules
    (`AshEnterprise.Compliance.PolicyAcknowledgementRules`), not the KYC bundle.
  * `AshEnterprise.Compliance.RuleTrial` — what a draft rule-set revision would change,
    measured against the recorded evaluations, with each flip
    (`AshEnterprise.Compliance.RuleTrialFlip`) acknowledged by a person
    (`AshEnterprise.Compliance.RuleTrialAcknowledgement`) before the draft goes into force
    (ADR 0077).
  * `AshEnterprise.Journeys.OperatedRun` — an operated run of a journey against this
    deployment, begun and finished by its runner, proven and dated here (ADR 0086).

  The `ash_compliance` resources themselves (catalogs, profiles, bundles,
  findings, evaluations, evidence) are listed in this domain unchanged: they
  resolve `AshEnterprise.Repo` through application env and are administered
  through the admin A2UI surfaces. See ADR 0033.

  The three `ash_events_projections` engine resources (checkpoint, dead
  letter, registry) are listed here too — not for access, but so their
  tables belong to this application's migration set, the same way the
  `ash_bpmn` resources live in `AshEnterprise.Bpmn`: the engine resolves
  repo and table prefix through application env, and codegen can only see
  resources a host domain declares.
  """

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshCompliance.Resources.Catalog
    resource AshCompliance.Resources.CatalogVersion
    resource AshCompliance.Resources.Control
    resource AshCompliance.Resources.ControlRevision
    resource AshCompliance.Resources.Profile
    resource AshCompliance.Resources.ProfileRevision
    resource AshCompliance.Resources.RuleSetRevision
    resource AshCompliance.Resources.PolicyBundle
    resource AshCompliance.Resources.TenantPolicySet
    resource AshCompliance.Resources.PolicyOverride
    resource AshCompliance.Resources.ControlMapping
    resource AshCompliance.Resources.Finding
    resource AshCompliance.Resources.ComplianceEvaluation
    resource AshCompliance.Resources.EvidenceArtifact

    resource AshEnterprise.Compliance.EventLog

    # The forge's declared operations (CC8.1's repository-settings sweep reads through
    # them). A gateway: no rows, no policies of its own.
    resource AshEnterprise.Compliance.GithubApi

    resource AshEnterprise.Compliance.Policy do
      define :publish_policy, action: :publish, args: [:policy_key, :title, :content]
      define :current_policies, action: :current

      define :current_policy do
        action :current
        get_by [:policy_key]
        not_found_error? false
      end

      define :policy_versions, action: :versions_of, args: [:policy_key]
      define :mint_policy, action: :mint
      define :supersede_policy, action: :supersede
    end

    resource AshEnterprise.Compliance.RuleTrial do
      define :measure_rule_set, action: :measure, args: [:rule_set_revision_id]
      define :rule_trials_for_revision, action: :for_revision, args: [:rule_set_revision_id]
      define :get_rule_trial, action: :read, get_by: [:id]
      define :put_rule_set_into_force, action: :put_into_force
    end

    resource AshEnterprise.Compliance.RuleTrialFlip

    resource AshEnterprise.Compliance.RuleTrialAcknowledgement do
      define :acknowledge_flip, action: :acknowledge, args: [:rule_trial_flip_id]
      define :acknowledge_flips, action: :acknowledge_batch, args: [:rule_trial_flip_ids]
    end

    resource AshEnterprise.Journeys.OperatedRun do
      define :begin_operated_run,
        action: :begin,
        args: [:journey, :locale, :version, :declaration_hash]

      define :finish_operated_run, action: :finish, args: [:manifest]
      define :close_operated_run_walk, action: :close_walk
      define :get_operated_run, action: :read, get_by: [:id]
    end

    # The projector engine's own bookkeeping. Listed for codegen and for the
    # DLQ/verify operations tasks; nothing outside the engine reads them.
    resource AshEvents.Projections.Checkpoint
    resource AshEvents.Projections.DeadLetter
    resource AshEvents.Projections.Registry
  end
end
