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
  (`AshEnterprise.RecordPage.key_for/2`); otherwise nothing says it is there. A relationship
  with a filter of its own is left out: the list would show what the filter hides. So is one
  through a join, whose join rows are listed instead when the type declares them.

  Composed again for every event, from the grants the reader holds then, and held on the
  server: what a browser sends is never read as a page.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  import Ash.Expr, only: [ref: 1]

  require Ash.Query

  alias Ash.Resource.Info
  alias AshA2ui.Label
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.Columns
  alias AshEnterprise.RecordPage
  alias AshEnterprise.RecordPage.Acts
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces

  @details "Details"
  @written ~w(modified_on created_on)a

  @doc "The words every record's page shows, for `AshEnterprise.Explore.Labels.messages/0`."
  @spec labels() :: [String.t()]
  def labels, do: [@details]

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
    plain = resource |> Info.public_relationships() |> Enum.filter(&keyed?(&1.destination))

    %{
      one: Enum.filter(plain, &(&1.type in [:belongs_to, :has_one] and by_id?(&1))),
      many: Enum.filter(plain, &(&1.type == :has_many and listable?(&1)))
    }
  end

  defp keyed?(resource), do: Info.resource?(resource) and Info.primary_key(resource) == [:id]

  defp by_id?(%{type: :belongs_to}), do: true
  defp by_id?(relationship), do: is_nil(Map.get(relationship, :manual))

  defp listable?(relationship) do
    relationship.source_attribute == :id and is_nil(relationship.manual) and
      is_nil(relationship.filter) and not Map.get(relationship, :no_attributes?, false) and
      not is_nil(
        Info.public_attribute(relationship.destination, relationship.destination_attribute)
      )
  end

  @doc """
  The surface of the record itself. Raises when the type cannot be drawn, which is a fault in
  this module and not in the reader's request.
  """
  @spec record!(RecordPage.opened(), term()) :: map()
  def record!(%{resource: resource} = opened, actor) do
    opened |> spec(actor) |> Explore.Page.resolve!(resource, "record")
  end

  @doc """
  The lists of related records, by relationship: those in `only` when it is given, else those
  with a record the reader may read.
  """
  @spec related!(RecordPage.opened(), term(), [atom()] | nil) :: [{atom(), map()}]
  def related!(%{resource: resource, record: record}, actor, only \\ nil) do
    for %{name: name} = relationship <- relationships(resource).many,
        is_nil(only) or name in only,
        not is_nil(RecordPage.key_for(relationship.destination, actor)),
        not is_nil(only) or any?(relationship, record, actor),
        do:
          {name,
           Explore.Page.related!(relationship.destination, actor,
             name: name,
             label: Label.humanize(name),
             by: {relationship.destination_attribute, record.id}
           )}
  end

  defp any?(%{destination: resource, destination_attribute: by}, record, actor) do
    resource
    |> Ash.Query.for_read(Info.primary_action!(resource, :read).name, %{},
      actor: actor,
      tenant: ActorContext.tenant(actor)
    )
    |> Ash.Query.filter(^ref(by) == ^record.id)
    |> Ash.exists?()
  end

  # --- the record -------------------------------------------------------------------------

  defp spec(%{resource: resource} = opened, actor) do
    columns = columns(resource)
    title = hd(columns).name
    state = state(tl(columns))
    heads = Enum.reject([title, state], &is_nil/1)
    links = links(resource, actor)
    # When it was written comes last, after what it says and what it belongs to.
    {written, said} =
      columns
      |> Enum.map(& &1.name)
      |> Enum.reject(&(&1 in heads))
      |> Enum.split_with(&(&1 in @written))

    acts = Acts.for_reader(opened, actor)
    receipts = Enum.filter(Enum.map(columns, & &1.name), &Explore.Page.receipt?(resource, &1))
    read = Atom.to_string(Info.primary_action!(resource, :read).name)

    %{
      "resource" => "type",
      "title" => Label.resource_name(resource),
      "components" =>
        [head(opened, title, state, read, acts)] ++
          details(said ++ Enum.map(links, & &1.name) ++ written) ++ Explore.Page.receipt(receipts),
      "fields" =>
        Enum.flat_map(columns, &field(&1, receipts)) ++
          Enum.map(links, &link/1) ++ acts.fields,
      "actions" => acts.actions,
      "contexts" =>
        [%{"name" => "record", "resource" => "type", "picker" => false}] ++
          if(receipts == [], do: [], else: [Explore.Page.receipt_context()])
    }
  end

  # The one row of a list held to the record: the only part of a composed page that can have
  # the actions of a record and a link. GAP: a spec has no page header
  # (lukegalea/ash_a2ui#324).
  defp head(opened, title, state, read, acts) do
    %{
      "kind" => "table",
      "name" => "this",
      "fields" => strings([title | List.wrap(state)]),
      "display" => "rows",
      "row_layout" =>
        put(%{"title" => Atom.to_string(title)}, state, "badge", state && Atom.to_string(state)),
      "read_action" => read,
      "context_filter" => %{"id" => "record"},
      "require_context" => ["record"],
      "row_actions" => acts.names
    }
    |> put(opened.own_page, "footer_link", own_page(opened.own_page))
  end

  defp own_page(nil), do: nil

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

  defp field(%{name: name} = column, receipts) do
    case Explore.Page.shown(column, name in receipts) do
      extra when extra == %{} -> []
      extra -> [Map.put(extra, "name", Atom.to_string(name))]
    end
  end

  defp put(map, off, _key, _value) when off in [nil, false], do: map
  defp put(map, _on, key, value), do: Map.put(map, key, value)

  defp strings(names), do: Enum.map(names, &Atom.to_string/1)
end
