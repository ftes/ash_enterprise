defmodule AshEnterprise.RecordPage.Page do
  @moduledoc """
  The surfaces of one record's page (`AshEnterprise.RecordPage`), composed for the reader from
  the record's type with `AshA2ui.Dynamic`:

    * the record itself: its name and state with what the reader may do to it
      (`AshEnterprise.RecordPage.Acts`) and the way to its own page, then every other
      attribute with one plain value (`AshEnterprise.Explore.Columns`), and a link for each
      record it refers to;
    * a list for each of its public to-many relationships that has a record the reader may
      read (`AshEnterprise.Explore.Page.related!/3`).

  A type is linked or listed only where the reader can open a page of it
  (`AshEnterprise.RecordPage.key_for/2`); otherwise nothing says it is there.

  ## Where the record sits

  The record's header carries a breadcrumb: the page that lists records of its kind, then the
  record's name, which the header adds as its title. A record opened through a surface
  (`/app/r/<surface>/<id>`) sits on that surface's page; any other sits on its type's Explore
  page. The list's name is in the reader's language (the process's Gettext locale).

  ## The rows of a list

  A relationship that is a column of the other type is asked by that column. One through a
  join, or with a filter of its own, is loaded as the reader, so the policies of both types,
  of the join and the relationship's own filter decide, and the list is held to the records
  that came back and reads them again. A composed page cannot say "related to" itself (GAP:
  lukegalea/ash_a2ui#326), so such a list holds the newest 500 at most, and its heading
  says so when there are more.

  The rows of a join are listed only when they say something of their own, such as a response
  to an invitation; otherwise the records they lead to are. A relationship computed by code of
  its own is in no list: what it means is its own page's to say.

  Composed again for every event, from the grants the reader holds then, and held on the
  server: what a browser sends is never read as a page.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  import Ash.Expr, only: [ref: 1]

  require Ash.Query

  alias Ash.Resource.Info
  alias AshEnterprise.Audit.{EventLog, EventSource}
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Columns, Labels}
  alias AshEnterprise.Mdm.SourceIdentity
  alias AshEnterprise.RecordPage
  alias AshEnterprise.RecordPage.{Acts, History}
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces

  @details "Details"
  @most 500
  # No relationship of a type has these names (`AshEnterpriseWeb.RecordLiveTest`).
  @history :history
  @sources :sources
  @sources_label "Sources"
  @all_history "History"
  @hot_history "History, the last 90 days"
  @written ~w(modified_on created_on)a

  @doc "The words every record's page shows, for `AshEnterprise.Explore.Labels.messages/0`."
  @spec labels() :: [String.t()]
  def labels,
    do: [
      @details,
      @all_history,
      @hot_history,
      @sources_label,
      "External id",
      "When",
      "Act",
      "Change",
      "By"
    ]

  @doc """
  What a page shows of a record of `resource`, whoever reads it: its attributes with one
  plain value (`AshEnterprise.Explore.Columns.every/1`), and the values it derives and has a
  receipt for, such as a person's address. What else a type keeps sealed is opened on its
  own page and not here.
  """
  @spec columns(Ash.Resource.t()) :: [%{name: atom(), kind: Columns.kind()}]
  def columns(resource) do
    receipted =
      for %{name: name, arguments: []} <- Info.public_calculations(resource),
          Explore.Page.receipt?(resource, name),
          do: %{name: name, kind: :calculation}

    Columns.every(resource) ++ receipted
  end

  @doc "The relationships of `resource` a page may link or list, whoever reads it."
  @spec relationships(Ash.Resource.t()) :: %{one: [map()], many: [map()]}
  def relationships(resource) do
    {many, one} =
      resource
      |> Info.public_relationships()
      |> Enum.filter(&(keyed?(&1.destination) and expressible?(&1)))
      |> Enum.split_with(&(&1.cardinality == :many))

    passed_through =
      for %{type: :many_to_many, join_relationship: join, through: through} <- many,
          says_nothing?(through),
          do: join

    %{one: one, many: Enum.reject(many, &(&1.name in passed_through))}
  end

  # Not one computed by code, nor a join with a filter of its own (no type has one).
  defp expressible?(%{type: :many_to_many, filter: filter}), do: is_nil(filter)
  defp expressible?(relationship), do: is_nil(Map.get(relationship, :manual))

  defp keyed?(resource), do: Info.resource?(resource) and Info.primary_key(resource) == [:id]

  defp says_nothing?(join), do: Enum.all?(Columns.every(join), &(&1.name in @written))

  # The column of the other type that is the relationship, when one is.
  defp by_column(%{type: :has_many, source_attribute: :id, filter: nil} = relationship) do
    %{destination: destination, destination_attribute: by} = relationship

    if not relationship.no_attributes? and not is_nil(Info.public_attribute(destination, by)),
      do: by
  end

  defp by_column(_relationship), do: nil

  @doc """
  The surface of the record itself. Raises when the type cannot be drawn, which is a fault in
  this module and not in the reader's request.
  """
  @spec record!(RecordPage.opened(), term()) :: map()
  def record!(%{resource: resource} = opened, actor) do
    acts = Acts.for_reader(opened, actor)

    opened
    |> spec(actor, acts)
    |> Explore.Page.resolve!(resource, "record", acts.from, crumbs(opened, actor))
  end

  # The page that lists records of the record's kind ("Where the record sits"); the header
  # ends the breadcrumb with its own title, the record's name. Without a list the reader can
  # open, there is no breadcrumb.
  defp crumbs(%{key: key, resource: resource}, actor) do
    case list_crumb(key, resource, actor) do
      nil -> nil
      list -> [list]
    end
  end

  defp list_crumb(key, resource, actor) do
    case Surfaces.fetch(key) do
      %{path: path, label: label} when is_binary(path) ->
        %{label: Surfaces.translate(label), href: path, live: :navigate}

      nil ->
        case Explore.fetch(key, actor) do
          {:ok, type} ->
            %{label: Labels.type(resource, nil), href: Explore.Page.path(type), live: :navigate}

          _not_explorable ->
            nil
        end

      _no_page ->
        nil
    end
  end

  @doc """
  The lists of related records, by relationship: those in `only` when it is given, else those
  with a record the reader may read.
  """
  @spec related!(RecordPage.opened(), term(), [atom()] | nil) :: [{atom(), map()}]
  def related!(opened, actor, only \\ nil),
    do: lists(opened, actor, only) ++ sources(opened, actor, only) ++ history(opened, actor, only)

  defp lists(%{resource: resource, record: record}, actor, only) do
    for %{name: name} = relationship <- relationships(resource).many,
        is_nil(only) or name in only,
        not is_nil(RecordPage.key_for(relationship.destination, actor)),
        {label, held_to} <- [held_to(relationship, record, actor)],
        not is_nil(only) or any?(relationship.destination, held_to, actor),
        do:
          {name,
           Explore.Page.related!(relationship.destination, actor,
             name: name,
             label: label,
             only: held_to,
             links: identifying(relationship.destination, held_to, actor)
           )}
  end

  # A row with no name of its own, such as an invitation, is told from the next by the records
  # it belongs to: all but the one this page is about.
  defp identifying(resource, {column, _value}, actor) do
    if Columns.naming(resource),
      do: [],
      else:
        for(
          %{type: :belongs_to, source_attribute: from} = relationship when from != column <-
            links(resource, actor),
          do: link(relationship)
        )
  end

  # Where the record comes from: for a golden record, the identity in each source system that
  # points at it, read as the reader, so a source they may not read takes no room.
  defp sources(%{resource: resource, id: id}, actor, only),
    do: crosswalk(resource, id, actor, only)

  defp crosswalk(resource, id, actor, only) do
    held_to = %{golden_resource: inspect(resource), golden_id: id}

    if (is_nil(only) or @sources in only) and
         not is_nil(RecordPage.key_for(SourceIdentity, actor)) and
         (not is_nil(only) or any?(SourceIdentity, held_to, actor)),
       do: [
         {@sources,
          Explore.Page.related!(SourceIdentity, actor,
            name: @sources,
            label: @sources_label,
            only: held_to,
            # Which source and what it knows the record by are what the row is.
            also: [:source, :stream, :external_id]
          )}
       ],
       else: []
  end

  # What happened to the record, newest first: the audit log's entries, for a reader who holds
  # the log's own grant, in the words of `AshEnterprise.RecordPage.History`. A table and not a
  # timeline: a timeline is drawn under a second heading, the log's name.
  defp history(%{resource: resource, id: id}, actor, only) do
    reader = [actor: actor, tenant: ActorContext.tenant(actor)]
    of = %{"resource" => to_string(resource), "record_id" => id}

    if (is_nil(only) or @history in only) and EventSource.audited?(resource) and
         (not is_nil(only) or History.any?(resource, id, reader)),
       do: [{@history, history_list(of, History.archived?(resource, id, reader), actor)}],
       else: []
  end

  defp history_list(of, archived?, actor) do
    entry =
      case RecordPage.key_for(EventLog, actor) do
        nil -> %{"name" => "act"}
        key -> %{"name" => "act", "link" => %{"surface" => key, "path" => ["id"]}}
      end

    Explore.Page.resolve!(
      %{
        "resource" => "type",
        "components" => [
          %{
            "kind" => "table",
            "heading" => if(archived?, do: @hot_history, else: @all_history),
            "fields" => ["occurred_at", "act", "change", "by"],
            "read_action" => "read",
            "query" => "records"
          }
        ],
        "queries" => [
          Explore.Page.held_to(
            %{
              "name" => "records",
              "default_sort" => [%{"field" => "occurred_at", "direction" => "desc"}],
              "page_size" => 10
            },
            of
          )
        ],
        "fields" => [%{"name" => "occurred_at", "label" => "When"}, entry]
      },
      EventLog,
      "record_#{@history}"
    )
  end

  # What a list is called, and the column and value (or values) its rows have.
  defp held_to(%{name: name} = relationship, record, actor) do
    case by_column(relationship) do
      nil ->
        ids = related_ids(relationship, record, actor)
        {label(name, length(ids)), {:id, Enum.take(ids, @most)}}

      column ->
        {Columns.label(name), {column, record.id}}
    end
  end

  defp label(name, count) when count > @most,
    do:
      gettext("%{list}, the newest %{count}",
        list: Labels.field(name, Labels.locale(nil)),
        count: @most
      )

  defp label(name, _count), do: Columns.label(name)

  # The ids a list is held to, newest first: one more than it holds when there are more. The
  # list reads them as the reader, so an id here is not yet a record they may see.
  #
  # Through a join they are what the join's rows say, of those the reader may read: an
  # aggregate over the relationship would not ask the join's policies. Anything else is an
  # aggregate and not a load, which would unseal columns nobody asked for.
  defp related_ids(%{type: :many_to_many, filter: nil} = relationship, record, actor) do
    %{through: join, source_attribute_on_join_resource: from} = relationship
    to = relationship.destination_attribute_on_join_resource

    join
    |> as_reader(actor)
    |> Ash.Query.filter(^ref(from) == ^record.id)
    |> Ash.Query.select([to])
    |> Ash.Query.sort(newest(join))
    |> Ash.Query.limit(@most + 1)
    |> Ash.read()
    |> or_none(&Enum.map(&1, fn row -> Map.fetch!(row, to) end))
  end

  defp related_ids(%{type: :has_many, name: name} = relationship, record, actor) do
    record.__struct__
    |> as_reader(actor)
    |> Ash.Query.select([:id])
    |> Ash.Query.filter(id == ^record.id)
    |> Ash.Query.aggregate(:related, :list, name,
      field: :id,
      query: [sort: newest(relationship.destination)]
    )
    |> Ash.read()
    |> or_none(&Enum.flat_map(&1, fn row -> row.aggregates.related end))
  end

  defp or_none({:ok, rows}, fun), do: fun.(rows)
  defp or_none({:error, %Ash.Error.Forbidden{}}, _fun), do: []
  defp or_none({:error, error}, _fun), do: raise(error)

  defp newest(resource) do
    case Columns.began(resource) do
      nil -> []
      column -> [{column, :desc}]
    end
  end

  defp as_reader(resource, actor) do
    Ash.Query.for_read(resource, Info.primary_action!(resource, :read).name, %{},
      actor: actor,
      tenant: ActorContext.tenant(actor)
    )
  end

  defp any?(_resource, {:id, []}, _actor), do: false

  defp any?(resource, {:id, ids}, actor),
    do: resource |> as_reader(actor) |> Ash.Query.filter(id in ^ids) |> Ash.exists?()

  defp any?(resource, held_to, actor) when is_map(held_to) do
    resource
    |> as_reader(actor)
    |> Ash.Query.do_filter(Enum.to_list(held_to))
    |> Ash.exists?()
  end

  defp any?(resource, {by, id}, actor) do
    resource
    |> as_reader(actor)
    |> Ash.Query.filter(^ref(by) == ^id)
    |> Ash.exists?()
  end

  # --- the record -------------------------------------------------------------------------

  defp spec(%{resource: resource} = opened, actor, acts) do
    columns = columns(resource)
    title = hd(columns).name
    # A state that says whether the record is in force is a fact with a mark, read in the
    # details; the header's tag cannot carry one.
    state =
      case state(tl(columns)) do
        nil -> nil
        state -> if Explore.Page.mark(resource, state) == %{}, do: state
      end

    # A header draws no receipt: a name that has one is read in the details as well.
    heads = Enum.reject([title, state], &(is_nil(&1) or Explore.Page.receipt?(resource, &1)))
    links = links(resource, actor)
    # A fact the title says is not said again (`told/2`), and when it was written comes
    # last, after what it says and what it belongs to.
    told = told(resource, title)

    {written, said} =
      columns
      |> Enum.map(& &1.name)
      |> Enum.reject(&(&1 in heads or &1 in told))
      |> Enum.split_with(&(&1 in @written))

    receipts = Enum.filter(Enum.map(columns, & &1.name), &Explore.Page.receipt?(resource, &1))
    read = Atom.to_string(Info.primary_action!(resource, :read).name)

    %{
      "resource" => "type",
      "title" => Labels.type_name(resource),
      "page_header" => header(resource, title, state, acts),
      "components" =>
        row(opened, title, read, acts) ++
          details(said ++ Enum.map(links, & &1.name) ++ written) ++
          Explore.Page.receipt(receipts),
      "fields" =>
        Enum.flat_map(columns, &field(resource, &1, receipts)) ++ Enum.map(links, &link/1),
      "contexts" =>
        [%{"name" => "record", "resource" => "type", "picker" => false}] ++
          if(receipts == [], do: [], else: [Explore.Page.receipt_context()])
    }
  end

  # What a title made by a calculation says: the columns its module reads (`load/3`), such as a
  # credential's kind and issuer. An expression is not read for them. A receipt is drawn for its
  # column all the same.
  defp told(resource, title) do
    with %{calculation: {module, opts}} <- Info.calculation(resource, title),
         {:module, _} <- Code.ensure_loaded(module),
         true <- function_exported?(module, :load, 3),
         {:ok, opts} <- module.init(opts) do
      resource
      |> Ash.Query.new()
      |> module.load(opts, %{actor: nil, tenant: nil, arguments: %{}, source_context: %{}})
      |> List.wrap()
      |> Enum.filter(&(is_atom(&1) and not Explore.Page.receipt?(resource, &1)))
    else
      _not_a_module_calculation -> []
    end
  end

  # The record's name is the title, and its type the small word over it.
  defp header(resource, title, state, acts) do
    %{
      "context" => "record",
      "title" => Atom.to_string(title),
      "eyebrow" => Labels.type_name(resource),
      "tags" => if(state, do: [%{"field" => Atom.to_string(state)}], else: []),
      "actions" =>
        if(acts.header?, do: Enum.map(acts.names, &%{"name" => &1, "run" => &1}), else: [])
    }
  end

  # The record's row under the header, for what the header cannot carry: the actions that ask
  # first or run something other than an update, and the way to the record's own page. GAP:
  # a detail card has neither (lukegalea/ash_a2ui#332).
  defp row(opened, title, read, acts) do
    names = if acts.header?, do: [], else: acts.names

    if names == [] and is_nil(opened.own_page) do
      []
    else
      [
        %{
          "kind" => "table",
          "name" => "this",
          "fields" => [Atom.to_string(title)],
          "display" => "rows",
          "row_layout" => %{"title" => Atom.to_string(title)},
          "read_action" => read,
          "context_filter" => %{"id" => "record"},
          "require_context" => ["record"],
          "row_actions" => names
        }
        |> then(
          &if opened.own_page, do: Map.put(&1, "footer_link", own_page(opened.own_page)), else: &1
        )
      ]
    end
  end

  defp own_page(%{surface: surface, path: path}),
    do: %{
      "href" => path,
      "label" => gettext("Open in %{page}", page: Surfaces.translate(surface.label))
    }

  defp details([]), do: []

  defp details(names) do
    [
      %{
        "kind" => "detail",
        "name" => "details",
        "label" => @details,
        "context" => "record",
        "fields" => strings(names),
        "hide_empty" => strings(names)
      }
    ]
  end

  # The column that says what state a record is in: its lifecycle, else its first choice.
  defp state(columns) do
    named =
      Enum.find(~w(status state lifecycle_status)a, fn name ->
        Enum.any?(columns, &(&1.name == name and &1.kind == :choice))
      end)

    named || Enum.find_value(columns, &(&1.kind == :choice && &1.name))
  end

  defp links(resource, actor) do
    Enum.reject(
      relationships(resource).one,
      &is_nil(RecordPage.key_for(&1.destination, actor))
    )
  end

  defp link(%{name: name, destination: destination}) do
    named =
      case Columns.naming(destination) do
        nil -> %{}
        column -> %{"link_label" => Atom.to_string(column)}
      end

    Map.merge(%{"name" => Atom.to_string(name), "link" => Atom.to_string(name)}, named)
  end

  defp field(resource, %{name: name} = column, receipts) do
    case Map.merge(
           Explore.Page.shown(column, name in receipts),
           Explore.Page.mark(resource, name)
         ) do
      extra when extra == %{} -> []
      extra -> [Map.put(extra, "name", Atom.to_string(name))]
    end
  end

  defp strings(names), do: Enum.map(names, &Atom.to_string/1)
end
