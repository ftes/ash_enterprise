defmodule AshEnterpriseWeb.A2ui.SaveSetUI do
  @moduledoc """
  The saved sets of a type, under its records on Explore (`AshEnterpriseWeb.ExploreLive`),
  and the form that keeps the exploration above: what to call it, and whether to keep the
  question or the records. The page supplies the type and the question from its own address;
  the form does not send them.

  `of/1` is the surface of one type's page.
  """

  use AshA2ui.Standalone

  alias AshA2ui.{Preset, Query}
  alias Spark.Dsl.Extension

  a2ui do
    for_resource AshEnterprise.Explore.SavedSet
    surface_id "explore_save"
    title "Saved sets"
    record_label "saved set"

    query :kept do
      sortable [:title, :kind, :created_on]
      default_sort created_on: :desc
      page_size 5

      empty_state title: "No saved sets of this type",
                  message: "Save what you asked above to open it again later."
    end

    component :table do
      section "Saved sets"
      fields [:title, :kind, :created_on]
      read_action :read
      query :kept

      row_link do
        label "Open"
        href :href
      end
    end

    component :form do
      fields [:title, :kind]
      create_action :save
    end

    field :title do
      label "Name"
    end

    field :kind do
      label "Keep"
    end

    field :created_on do
      label "Saved on"
    end
  end

  @doc "This surface, listing the sets of the type called `key` and no other."
  @spec of(String.t()) :: map()
  def of(key) do
    entities =
      spark_dsl_config()
      |> Extension.get_entities([:a2ui])
      |> Enum.map(fn
        %Query{name: :kept} = query ->
          held = %Preset{name: :of_type, filter: [type: key]}
          %{query | presets: [held], default_preset: :of_type, preset_picker: false}

        entity ->
          entity
      end)

    Map.update!(spark_dsl_config(), [:a2ui], &%{&1 | entities: entities})
  end
end
