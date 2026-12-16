defmodule AshEnterprise.Mdm.MatchRuleSet do
  @moduledoc """
  Per-tenant match rules as data (ADR 0017/0054): one row per golden
  resource VERSION, holding the rules `AshMdm.Match` scores a pair with (its
  kinds, guards and the way they add up are documented there). No thresholds —
  those are band tables (ADR 0041). Activation supersedes and is person-gated,
  exactly like Mapping.

  `rules_text` says the rules in sentences; `AshEnterpriseWeb.A2ui.MdmActiveRulesUI`
  shows the ones in force.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Mdm,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    policies?: false

  use AshMdm.Resources,
      {:match_rule_set, repo: AshEnterprise.Repo, table: "mdm_match_rule_sets", tenant?: true}

  actions do
    read :in_force do
      description "The rule sets scoring records now: one per kind of record."
      filter expr(status == :active)
      pagination offset?: true, countable: true, required?: false
    end
  end

  calculations do
    calculate :rules_text,
              :string,
              {AshMdm.Calculations.MatchText, of: :rules, words: AshEnterprise.Mdm.MatchWords} do
      public? true
      description "What each rule counts for, in sentences computed from the rules."
    end

    calculate :audit_text, :string, AshEnterprise.Mdm.Calculations.AuditFindingsText do
      public? true

      description "What the random check of the band table found for pairs these rules scored (AshEnterprise.Mdm.Audit)."
    end
  end

  policies do
    # `policies?: false` + explicit set (the HumanVerdict drill): the
    # person-only gate must precede the grant union, and the inherited set
    # opens with bypasses that would let a system actor reach :activate.
    policy action(:activate) do
      authorize_if AshEnterprise.SystemOne.Checks.PersonActor
    end

    bypass AshBpmn.Checks.AshBpmnInteraction do
      authorize_if always()
    end

    bypass AshDecisions.Checks.AshDecisionsInteraction do
      authorize_if always()
    end

    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if AshPlatform.Security.Checks.RoleGrant
      authorize_if AshPlatform.Security.Checks.SharedWithActor
      authorize_if AshPlatform.Security.Checks.HierarchyGrant
    end
  end

  code_interface do
    define :by_id, action: :read, get_by: [:id], not_found_error?: false
  end
end
