defmodule AshEnterpriseWeb.A2ui.ExploreUI do
  @moduledoc """
  The front of Explore: the types the reader may read, by the part of the application they
  belong to. A type opens the page that lists its records
  (`AshEnterprise.Explore.Page`), which is composed for the reader and has no module of its
  own.

  A type the reader may not read is not here, and nothing says so: no count and no greyed
  row (`AshEnterprise.Explore`).

  Under them, the sets the reader saved from a type's page and any shared with them
  (`AshEnterprise.Explore.SavedSet`).

  Served at `/app/explore`, behind the `ont_explore` flag.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Explore.Type
    surface_id "explore"
    title "Explore"
    record_label "type"

    query :types do
      search_fields [:name, :area]
      sortable [:area, :name]
      default_sort area: :asc, name: :asc
      page_size 50
      max_page_size 250

      empty_state title: "Nothing to explore",
                  message: "None of your roles lets you read records yet."
    end

    query :saved do
      search_fields [:title]
      sortable [:title, :kind, :created_on]
      default_sort created_on: :desc
      page_size 10

      empty_state title: "No saved sets",
                  message: "Open a type, ask for what you need, and save it there."
    end

    component :table do
      fields [:name, :area]
      read_action :read
      query :types
      # The types are those of this build, whatever scenario the address names.
      world :live

      row_link do
        label "Open"
        href :href
      end
    end

    # The sets the reader kept, and any shared with them.
    component :table, :saved_sets do
      resource AshEnterprise.Explore.SavedSet
      section "Saved sets"
      fields [:title, :type_name, :kind, :created_on]
      read_action :read
      query :saved
      world :live

      row_link do
        label "Open"
        href :href
      end
    end

    field :title do
      label "Saved set"
    end

    field :type_name do
      label "Type"
    end

    field :kind do
      label "Keeps"
    end

    field :created_on do
      label "Saved on"
    end

    field :name do
      label "Type"
    end

    field :area do
      label "Area"
    end
  end
end
