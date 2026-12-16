defmodule AshEnterpriseWeb.A2ui.MdmActiveRulesUI do
  @moduledoc """
  A2UI surface over the match rule sets in force
  (`AshEnterprise.Mdm.MatchRuleSet`'s `:in_force`): for each kind of record, what
  each rule counts for, in sentences computed from the rule itself.

  Beside the rules, what stewards found when they checked pairs these rules
  scored at random (`AshEnterprise.Mdm.Audit`): how often the band table would
  have merged two different records, or kept one record apart.

  Read-only by decision. A rule set goes into force from a proposal a person
  activates (`AshEnterpriseWeb.A2ui.MdmMatchRuleProposalUI`) or through its own
  person-gated action, never from here.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource(AshEnterprise.Mdm.MatchRuleSet)
    surface_id("mdm_active_rules")
    title("Match rules in force")
    record_label("rule set")

    context :rule_set do
      resource(AshEnterprise.Mdm.MatchRuleSet)
      record_name(:golden_resource)
      picker(false)
    end

    query :default do
      sortable([:golden_resource, :version])
      default_sort(golden_resource: :asc)
      page_size(25)
    end

    component :table do
      fields([:golden_resource, :version, :combine])
      read_action(:in_force)
      query(:default)
      select_context(:rule_set)
      row_actions([])

      row_layout do
        title(:golden_resource)
        meta([:version, :combine])
        columns(2)
      end
    end

    component :detail, :rule_set_detail do
      context(:rule_set)
      no_record_text("Choose a rule set to read its rules.")
      fields([:golden_resource, :version, :rules_text, :audit_text, :content_hash])
    end

    field :golden_resource do
      label("Kind of record")
    end

    field :combine do
      label("How the rules add up")
    end

    field :rules_text do
      label("Rules")
    end

    field :audit_text do
      label("Checked at random")
    end

    field :content_hash do
      label("Content hash (pairs scored by these rules name it)")
    end
  end
end
