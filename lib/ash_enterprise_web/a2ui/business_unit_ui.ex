defmodule AshEnterpriseWeb.A2ui.BusinessUnitUI do
  @moduledoc """
  A2UI surface for the business-unit hierarchy.

  `path` and `depth` are surfaced read-only. They are platform-maintained
  (`MaintainBusinessUnitPath`) and showing them is genuinely useful when
  debugging why a `:deep` grant reaches what it reaches — the materialized path
  *is* the explanation.

  Reparenting is not offered here. It rewrites the path of an entire subtree and
  silently changes what every `:deep` grant scoped above it can see, which is a
  deliberate administrative act rather than an inline table edit.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Accounts.BusinessUnit
    surface_id "business_units"
    title "Business units"
    record_label("business unit")

    query :default do
      search_fields [:name]
      sortable [:name, :depth, :path]

      # Sorting by `path` is what makes the surface a tree rather than a list.
      # Every segment is a fixed-width UUID, so lexicographic path order is
      # exactly depth-first pre-order and each unit lands directly beneath its
      # parent -- which is the ordering `tree_label`'s indentation assumes.
      # Siblings therefore order by id rather than by name; sorting by name
      # instead would separate a parent from its children entirely.
      default_sort path: :asc
      page_size 50
    end

    context :business_unit do
      resource AshEnterprise.Accounts.BusinessUnit
      picker false
    end

    component :table do
      # A narrow column beside its record: the grid stays a grid (ADR 0091,
      # display :compact) — one-line rows, the leading columns that fit.
      display :compact
      fields [:tree_label, :breadcrumb, :is_disabled]
      read_action :read
      query :default
      select_context :business_unit

      # A CSV of the units the reader can read, re-read as them through `:read` with
      # the current search (ash_a2ui's export). `name`, `division_name` and
      # `cost_center` are loaded for the export only; the table does not show them.
      # The bulk path is `GET /api/exports/business_units`.
      export do
        filename "business-units.csv"
        columns [:name, :breadcrumb, :division_name, :cost_center, :is_disabled]
        column_select true
      end

      row_layout do
        title :tree_label
        badge :is_disabled
        badge_text true: "Disabled", false: "Active"
        meta [:breadcrumb]
        columns 1
      end
    end

    field :tree_label do
      # The name, indented by depth. A2UI has nowhere to express indentation --
      # no component in any version of the spec carries a padding or spacing
      # property -- but every Text value is rendered as markdown, so the indent
      # travels inside the string. See the calculation on the resource.
      label "Name"
    end

    field :breadcrumb do
      # Replaces `path`, which was a chain of UUIDs: at body size in a
      # proportional font it was the most visually prominent thing on the row,
      # dominating the name, while being a debugging aid nobody reads. Same
      # chain, resolved to names. `path` itself is unchanged -- it is an
      # authorization structure, and this is only its display.
      label "Ancestry"
    end

    component :detail, :business_unit_detail do
      context :business_unit
      no_record_text "Choose a business unit to see it here."
      fields [:name, :division_name, :cost_center, :parent, :children, :is_disabled]
    end

    # Record inspector (ADR 0091): the detail sits beside the list as a
    # compact table, not below it. Selecting a row puts the record in the
    # address; at phone width the selection activates the record tab, and
    # the list tab returns.
    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:business_unit]

      column :record,
        weight: 2,
        min: 320,
        expanded: true,
        components: [:business_unit_detail],
        label: "Record"
    end

    field :parent do
      label "Parent"
      link :parent_business_unit
      link_label :name
    end

    field :children do
      label "Units under it"
      links :child_business_units
      link_label :name
    end

    component :form do
      fields [:name, :division_name, :cost_center]
      create_action :create
    end
  end
end
