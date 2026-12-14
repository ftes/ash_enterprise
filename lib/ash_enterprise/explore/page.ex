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

  GAP: a composed surface has no bulk actions (lukegalea/ash_a2ui#179), so they are put on
  the resolved surface here, and checked by the library's own verifiers again.
  """

  alias Ash.Resource.Info
  alias AshA2ui.{Component, Dynamic, Label}
  alias AshEnterprise.Explore.Columns
  alias AshEnterprise.Provenance.ReceiptSource
  alias AshEnterprise.Surfaces
  alias Spark.Dsl.Extension

  @path "/app/explore"
  @page_size 25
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
    title = Label.resource_name(resource)

    {names, _actions} = bulk = bulk(resource, actor)

    {:ok, surface} =
      Dynamic.resolve(spec(type, columns, title, actor, names, opts),
        allowlist: %{"type" => resource, "receipt_address" => AshA2ui.Receipt.Address},
        sources: %{"provenance" => ReceiptSource},
        surface_id: "explore",
        # Nobody wrote these words for this page: they are looked up as any label is.
        imported?: true
      )

    %{resource: resource, title: title, surface: with_bulk(surface.dsl_state, bulk)}
  end

  defp spec(%{resource: resource}, columns, title, actor, bulk, opts) do
    names = Enum.map(columns, & &1.name)
    receipts = Enum.filter(names, &receipt?(resource, &1))

    %{
      "resource" => "type",
      "title" => title,
      "components" => [resource |> table(names) |> laid_out(names, bulk) | receipt(receipts)],
      "queries" => [columns |> query(opts[:asked] || []) |> held_to(opts[:only])],
      "fields" => fields(resource, columns, receipts, actor, bulk),
      "contexts" => if(receipts == [], do: [], else: [receipt_context()])
    }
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

  # The library's grid draws no row to select, so rows that can be selected are laid out.
  defp laid_out(table, _names, []), do: table

  defp laid_out(table, [title | rest], _bulk) do
    layout = %{"title" => Atom.to_string(title), "meta" => strings(rest), "columns" => 2}
    Map.put(table, "row_layout", layout)
  end

  # One preset that is always on and draws no picker: nothing an address holds undoes it.
  defp held_to(query, nil), do: query

  defp held_to(query, ids) do
    Map.merge(query, %{
      "presets" => [%{"name" => "members", "filter" => %{"id" => ids}}],
      "default_preset" => "members",
      "preset_picker" => false
    })
  end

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

  # The first column opens the record on its own page, when the type has one that is open to
  # the reader; the link is authorized again where it leads (`/app/r`).
  defp fields(resource, [first | rest], receipts, actor, bulk) do
    link =
      case Surfaces.record_surface(resource) do
        nil -> %{}
        page -> if Surfaces.open?(page, actor), do: link(page), else: %{}
      end

    for {column, extra} <- [{first, link} | Enum.map(rest, &{&1, %{}})],
        extra = Map.merge(extra, shown(column, column.name in receipts, bulk)),
        extra != %{},
        do: Map.put(extra, "name", Atom.to_string(column.name))
  end

  defp shown(column, receipt?, bulk) do
    label = Columns.label(column.name)

    %{}
    |> then(&if label != Label.humanize(column.name), do: Map.put(&1, "label", label), else: &1)
    |> then(&if receipt?, do: Map.put(&1, "receipt", true), else: &1)
    # The grid writes a date for people; a laid-out row is told to.
    |> then(&if bulk != [] and column.kind == :date, do: Map.put(&1, "format", "date"), else: &1)
  end

  defp link(page), do: %{"link" => %{"surface" => Atom.to_string(page.key), "path" => ["id"]}}

  # Where the value came from (ADR 0078): a field with an address beside it. The address is
  # empty, so nothing is drawn, for a reader whose receipts are not turned on.
  defp receipt?(resource, name) do
    Enum.any?(Info.public_calculations(resource), &(Atom.to_string(&1.name) == "#{name}_receipt"))
  end

  defp receipt([]), do: []

  defp receipt(_some) do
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

  defp receipt_context,
    do: %{"name" => "receipt", "resource" => "receipt_address", "picker" => false}

  defp strings(names), do: Enum.map(names, &Atom.to_string/1)

  # --- bulk actions -----------------------------------------------------------------------

  defp with_bulk(dsl_state, {[], _actions}), do: dsl_state

  defp with_bulk(dsl_state, {names, actions}) do
    entities =
      dsl_state
      |> Extension.get_entities([:a2ui])
      |> Enum.map(fn
        %Component{name: :table} = table -> %{table | bulk_actions: names}
        entity -> entity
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
