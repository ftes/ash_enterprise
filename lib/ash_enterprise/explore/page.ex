defmodule AshEnterprise.Explore.Page do
  @moduledoc """
  The page of one type on Explore: an `AshA2ui.Dynamic` surface composed for the reader from
  the type's columns (`AshEnterprise.Explore.Columns`).

  The query names what this reader may filter, range, sort and search by, and the library
  refuses everything else, from an address as from a message. The default order is the date
  the record was created, newest first: no order ever reads a column that could be hidden.

  Composed again for every event, from the grants the reader holds then, and held on the
  server: what a browser sends is never read as a page.

  ## Bulk actions

  A type offers here the bulk actions its own page offers, when that page is open to the
  reader, with the same condition on each. Each selected record is read again as the reader
  and goes through its own action, under that action's policies (`AshA2ui.Bulk`): one they
  may not act on is refused and counted, and the rest go through.

  The rows are ticked in the grid itself, so a type with bulk actions is drawn as any other.

  GAP: a composed surface has no bulk actions (lukegalea/ash_a2ui#179), so they are put on
  the resolved surface here, and checked by the library's own verifiers again.
  """

  alias Ash.Resource.Info
  alias AshA2ui.{Component, Dynamic, Label}
  alias AshEnterprise.Explore.{Columns, Labels}
  alias AshEnterprise.Provenance.ReceiptSource
  alias AshEnterprise.{RecordPage, Surfaces}
  alias Spark.Dsl.Extension

  @path "/app/explore"
  @page_size 25
  @related_page_size 5
  # Pickers drawn above a table: the first few, in column order.
  @max_filters 4

  @type t :: %{
          surface: map(),
          resource: Ash.Resource.t(),
          title: String.t()
        }

  @every_type "All types"
  @receipt "Where this came from"

  @doc "The words every type's page shows, for `AshEnterprise.Explore.Labels.messages/0`."
  @spec labels() :: [String.t()]
  def labels, do: [@every_type, @receipt]

  @doc "The address of the page that lists the types."
  @spec path() :: String.t()
  def path, do: @path

  @doc "The address of a type's page."
  @spec path(AshEnterprise.Explore.explorable()) :: String.t()
  def path(%{key: key}), do: @path <> "?" <> URI.encode_query(type: key)

  @doc """
  The surface of `type` for `actor`: the DSL state `AshA2ui.LiveRenderer` draws. Raises when
  the type cannot be drawn, which is a fault in this module and not in the reader's request.

  `asked:` names columns an address filters or ranges by (`AshEnterprise.Explore.Question`):
  they get their pickers beside the first few, when the reader may ask about them. Another
  reader's page may draw others first, and an address means the same on both.

  `only:` is a list of record ids the page is held to, whatever else is asked.
  """
  @spec build!(AshEnterprise.Explore.explorable(), term(), keyword()) :: t()
  def build!(%{resource: resource} = type, actor, opts \\ []) do
    columns = Columns.for_reader(resource, actor)
    title = Labels.type_name(resource)

    surface = type |> spec(columns, title, actor, opts) |> resolve!(resource, "explore")
    %{resource: resource, title: title, surface: with_bulk(surface, bulk(resource, actor))}
  end

  @doc """
  The records of `resource` that belong to one other record, as a list on that record's page
  (`AshEnterprise.RecordPage`): the same columns and links, `only:` the rows that have one
  value, or one of some values, in one column (`{column, value}`), or one value in each of
  some columns (a map), newest first, a few at a time, with nothing to ask. The columns it is
  held to are the same in every row, so they are not drawn.
  `name:` tells the lists of one page apart and `label:` heads this one. `links:` are fields,
  each of which leads to another record, drawn before the columns. `also:` are columns the list
  is about that a list of the type leaves out, such as a key another system gives a row or a
  name kept as a word with no list of choices: they come first.

  When a record was last changed is its own page's to say, and so is when it was made, where
  a row has another date. A date a row has no value for is left out of it.
  """
  @spec related!(Ash.Resource.t(), term(), keyword()) :: map()
  def related!(resource, actor, opts) do
    # What the list is about, which a list of the type would leave out: it comes first.
    also = for name <- Keyword.get(opts, :also, []), do: %{name: name, kind: :text, open?: false}

    columns =
      also ++
        Enum.reject(
          brief(Columns.for_reader(resource, actor)),
          &(&1.name in Keyword.get(opts, :also, []))
        )

    # A column every row holds the same value in says nothing a row's neighbour does not.
    held_names = opts |> Keyword.fetch!(:only) |> held() |> Map.keys()

    columns =
      columns
      |> Enum.reject(&(Atom.to_string(&1.name) in held_names))
      |> within(resource, Keyword.fetch!(opts, :only))

    names = Enum.map(columns, & &1.name)
    receipts = Enum.filter(names, &receipt?(resource, &1))
    links = Keyword.get(opts, :links, [])
    held = held(Keyword.fetch!(opts, :only))

    table =
      resource
      |> table(names)
      |> Map.update!("fields", &(Enum.map(links, fn link -> link["name"] end) ++ &1))
      |> Map.delete("footer_link")
      |> Map.put("heading", Keyword.fetch!(opts, :label))
      |> hide_empty_dates(columns)

    query =
      held_to(
        %{
          "name" => "records",
          "default_sort" => newest(Columns.began(resource)),
          "page_size" => @related_page_size
        },
        held
      )

    resolve!(
      %{
        "resource" => "type",
        "title" => Keyword.fetch!(opts, :label),
        "components" => [table | receipt(receipts)],
        "queries" => [query],
        "fields" => links ++ fields(resource, columns, receipts, actor),
        "contexts" => if(receipts == [], do: [], else: [receipt_context()])
      },
      resource,
      "record_#{Keyword.fetch!(opts, :name)}"
    )
  end

  # The rows of one record's own list are named without that record, where their type has a
  # name that leaves it out (`short_title`): a clinician's credentials are "Licence 123", not
  # "Licence 123, Imogen Hale" on Imogen Hale's own page.
  defp within(columns, resource, {column, _value}) when column != :id do
    short? =
      match?(
        %{arguments: [], type: Ash.Type.String},
        Info.public_calculation(resource, :short_title)
      )

    if short?,
      do:
        Enum.map(
          columns,
          &if(&1.name == :title, do: %{&1 | name: :short_title}, else: &1)
        ),
      else: columns
  end

  defp within(columns, _resource, _held_to), do: columns

  defp held({column, value}), do: %{Atom.to_string(column) => value}
  defp held(by), do: Map.new(by, fn {column, value} -> {Atom.to_string(column), value} end)

  defp brief(columns) do
    columns = Enum.reject(columns, &(&1.name == :modified_on))
    dated? = Enum.any?(columns, &(&1.kind == :date and &1.name != :created_on))
    if dated?, do: Enum.reject(columns, &(&1.name == :created_on)), else: columns
  end

  defp newest(nil), do: []
  defp newest(column), do: [%{"field" => Atom.to_string(column), "direction" => "desc"}]

  @doc """
  Resolves a composed `spec` over `resource`, the one type it may name. `actions_from`: the
  declared pages that have the word on the actions it offers. `crumbs`: the breadcrumb of the
  spec's page header, as `AshA2ui.Dynamic.resolve/2` takes it.
  """
  @spec resolve!(map(), Ash.Resource.t(), String.t(), [module()], [map()] | nil) :: map()
  def resolve!(spec, resource, surface_id, actions_from \\ [], crumbs \\ nil) do
    {:ok, surface} =
      Dynamic.resolve(
        spec,
        [
          allowlist: %{"type" => resource, "receipt_address" => AshA2ui.Receipt.Address},
          sources: %{"provenance" => ReceiptSource},
          surface_id: surface_id,
          # Nobody wrote these words for this page: they are looked up as any label is.
          imported?: true
        ] ++
          if(actions_from == [], do: [], else: [actions_from: actions_from]) ++
          if(crumbs, do: [crumbs: crumbs], else: [])
      )

    surface.dsl_state
  end

  defp spec(%{resource: resource}, columns, title, actor, opts) do
    names = Enum.map(columns, & &1.name)
    receipts = Enum.filter(names, &receipt?(resource, &1))

    %{
      "resource" => "type",
      "title" => title,
      "components" => [table(resource, names) | receipt(receipts)],
      "queries" => [columns |> query(opts[:asked] || []) |> held_to(members(opts[:only]))],
      "fields" => fields(resource, columns, receipts, actor),
      "contexts" => if(receipts == [], do: [], else: [receipt_context()])
    }
  end

  # A date the record has not reached yet, such as when a pending credential was activated, is
  # left out of its row and not drawn as a dash.
  defp hide_empty_dates(table, columns) do
    case for(%{kind: :date, name: name} <- columns, do: Atom.to_string(name)) do
      [] -> table
      dates -> Map.put(table, "hide_empty", dates)
    end
  end

  defp table(resource, names) do
    %{
      "kind" => "table",
      "fields" => strings(names),
      "read_action" => Atom.to_string(Info.primary_action!(resource, :read).name),
      "query" => "records",
      "footer_link" => %{"href" => @path, "label" => @every_type}
    }
  end

  # One preset that is always on and draws no picker: nothing an address holds undoes it.
  @doc "`query`, held to the rows that have the values of `filter`, whatever an address asks."
  @spec held_to(map(), map() | nil) :: map()
  def held_to(query, nil), do: query

  def held_to(query, filter) do
    Map.merge(query, %{
      "presets" => [%{"name" => "members", "filter" => filter}],
      "default_preset" => "members",
      "preset_picker" => false
    })
  end

  defp members(nil), do: nil
  defp members(ids), do: %{"id" => ids}

  defp query(columns, asked) do
    filters = columns |> Columns.open([:choice, :flag]) |> first(@max_filters, asked)
    # Two boxes each, so the first only, and the date the rows are in order of.
    {created, ranges} =
      columns |> Columns.open([:date, :number]) |> Enum.split_with(&(&1 == :created_on))

    %{
      "name" => "records",
      "sortable" => columns |> Columns.open([:text, :choice, :date, :number, :flag]) |> strings(),
      "default_sort" => [%{"field" => "created_on", "direction" => "desc"}],
      "page_size" => @page_size,
      "max_page_size" => 100
    }
    |> put_names("search_fields", Columns.open(columns, [:text]))
    |> put_names("filters", filters)
    |> put_names("range_filters", first(ranges, 1, asked) ++ created)
  end

  defp first(names, count, asked) do
    {shown, rest} = Enum.split(names, count)
    shown ++ Enum.filter(rest, &(Atom.to_string(&1) in asked))
  end

  defp put_names(query, _key, []), do: query
  defp put_names(query, key, names), do: Map.put(query, key, strings(names))

  # The first column opens the record's page, when there is one for the reader
  # (`AshEnterprise.RecordPage.key_for/2`); it is authorized again where it leads (`/app/r`).
  defp fields(resource, [first | rest], receipts, actor) do
    link =
      case RecordPage.key_for(resource, actor) do
        nil -> %{}
        key -> %{"link" => %{"surface" => key, "path" => ["id"]}}
      end

    for {column, extra} <- [{first, link} | Enum.map(rest, &{&1, %{}})],
        extra = Map.merge(extra, shown(column, column.name in receipts)),
        extra = Map.merge(extra, mark(resource, column.name)),
        extra != %{},
        do: Map.put(extra, "name", Atom.to_string(column.name))
  end

  @doc "What a composed page says of `column`: a label of its own, and its receipt."
  @spec shown(%{name: atom()}, boolean()) :: map()
  def shown(column, receipt?) do
    label = Columns.label(column.name)

    %{}
    |> then(&if label != Label.humanize(column.name), do: Map.put(&1, "label", label), else: &1)
    |> then(&if receipt?, do: Map.put(&1, "receipt", true), else: &1)
  end

  @doc """
  Whether `name` has a receipt, where its value came from (ADR 0078): a field with an address
  beside it. The address is empty, so nothing is drawn, for a reader whose receipts are not
  turned on.
  """
  @spec receipt?(Ash.Resource.t(), atom()) :: boolean()
  def receipt?(resource, name) do
    Enum.any?(Info.public_calculations(resource), &(Atom.to_string(&1.name) == "#{name}_receipt"))
  end

  @doc """
  The mark beside `name`, whether its value is in force (`AshA2ui.Mark`), where the type gives
  one: a public `<name>_mark` calculation. Nothing where it gives none.
  """
  @spec mark(Ash.Resource.t(), atom()) :: map()
  def mark(resource, name) do
    mark = "#{name}_mark"

    if Enum.any?(Info.public_calculations(resource), &(Atom.to_string(&1.name) == mark)),
      do: %{"mark" => %{"calc" => mark}},
      else: %{}
  end

  @doc "The card a page with `receipts` opens them in, and none for a page without."
  @spec receipt([atom()]) :: [map()]
  def receipt([]), do: []

  def receipt(_some) do
    [
      %{
        "kind" => "receipt",
        "name" => "provenance",
        "label" => @receipt,
        "context" => "receipt",
        "source" => "provenance"
      }
    ]
  end

  @doc "The selection that card reads."
  @spec receipt_context() :: map()
  def receipt_context,
    do: %{"name" => "receipt", "resource" => "receipt_address", "picker" => false}

  defp strings(names), do: Enum.map(names, &Atom.to_string/1)

  # --- bulk actions -----------------------------------------------------------------------

  defp with_bulk(dsl_state, {[], _actions}), do: dsl_state

  defp with_bulk(dsl_state, {names, actions}) do
    entities =
      dsl_state
      |> Extension.get_entities([:a2ui])
      |> Enum.map(fn
        %Component{name: :table} = table ->
          %{table | bulk_actions: names, bulk_selection: :grid}

        entity ->
          entity
      end)

    dsl_state
    |> Map.update!([:a2ui], &%{&1 | entities: entities ++ actions})
    |> verified!()
  end

  # The bulk actions of the type's own pages that are open to the reader, and what those
  # pages declare of each.
  defp bulk(resource, actor) do
    declared =
      for %{ui: ui} = page when not is_nil(ui) <- Surfaces.all(),
          page.resource == resource and Surfaces.open?(page, actor),
          names = page_bulk(ui, resource),
          names != [],
          do: {names, Enum.filter(AshA2ui.Info.action_settings(ui), &(&1.name in names))}

    {names, actions} = Enum.unzip(declared)
    {names |> List.flatten() |> Enum.uniq(), actions |> List.flatten() |> Enum.uniq_by(& &1.name)}
  end

  # Those of its first table that has any: a page's other lists hold their own kind of row
  # (one's own requests, say), and what they offer makes no sense of the rest.
  defp page_bulk(ui, resource) do
    ui
    |> AshA2ui.Info.components()
    |> Enum.find(%{bulk_actions: []}, fn table ->
      table.name == :table and table.resource in [nil, resource] and table.bulk_actions != []
    end)
    |> Map.fetch!(:bulk_actions)
  end

  defp verified!(dsl_state) do
    for verifier <- AshA2ui.verifiers(), {:error, error} <- [verifier.verify(dsl_state)] do
      raise error
    end

    dsl_state
  end
end
