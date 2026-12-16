defmodule AshEnterpriseWeb.A2ui.PolicyBundleUI do
  @moduledoc """
  A2UI surface over compiled policy bundles — the lifecycle view: which
  bundle is active for which tenant, what hash it carries, when it went live.

  The lifecycle transitions (compile/activate/retire) are deliberate
  non-features here: bundle changes flow through the reviewed compile path,
  not through a table row edit.

  Each bundle lists what the rule sets it was compiled from left to their order
  (`warnings`, `AshCompliance.Compiler.Warnings`): a rule that two active rule sets of
  one layer declare differently, or a rule set with more than one active revision. The
  page's own words say what a line means; the line itself holds only the rule (or the
  rule set) and the rule sets with their revisions, so it reads the same in every
  language.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshCompliance.Resources.PolicyBundle
    surface_id "compliance-bundles"

    query :default do
      sortable [:organization_id, :status]
      page_size 25
    end

    component :table do
      description "A line under “Decided by the order of the rule sets” names a rule, or a rule set, and the active rule sets that say different things about it. The first one named applies, but nobody chose it. Make the rule sets agree, or retire one."
      fields [:organization_id, :status, :content_hash, :manifest_revision, :active_at, :warnings]
      read_action :read
      query :default

      row_layout do
        title :organization_id
        badge :status
        meta [:content_hash, :warnings]
        columns 1
      end
    end

    field :warnings do
      label "Decided by the order of the rule sets"
      pairs true
    end
  end
end
