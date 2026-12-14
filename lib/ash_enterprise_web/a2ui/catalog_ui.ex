defmodule AshEnterpriseWeb.A2ui.CatalogUI do
  @moduledoc """
  A2UI surface over compliance catalogs — the top of the control plane:
  which catalogs exist, for whom, and which OSCAL document they came from.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshCompliance.Resources.Catalog
    surface_id "compliance-catalogs"

    query :default do
      sortable [:name]
      page_size 25
    end

    context :catalog do
      resource AshCompliance.Resources.Catalog
      picker false
    end

    component :table do
      # A narrow column beside its record: the grid stays a grid (ADR 0091,
      # display :compact) — one-line rows, the leading columns that fit.
      display :compact
      fields [:name, :organization_id, :oscal_uuid, :description]
      read_action :read
      query :default
      select_context :catalog

      row_layout do
        title :name
        meta [:oscal_uuid]
        columns 1
      end
    end

    component :detail, :catalog_detail do
      context :catalog
      no_record_text "Choose a catalog to see it here."
      fields [:name, :oscal_uuid, :description]
    end

    # Record inspector (ADR 0091): the detail sits beside the list as a
    # compact table, not below it. Selecting a row puts the record in the
    # address; at phone width the selection activates the record tab, and
    # the list tab returns.
    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:catalog]

      column :record,
        weight: 2,
        min: 320,
        expanded: true,
        components: [:catalog_detail],
        label: "Record"
    end
  end
end
