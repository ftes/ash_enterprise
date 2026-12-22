defmodule AshEnterprise.Assistant.Composer do
  @moduledoc """
  Turns the assistant's small `compose_surface` request into an
  `AshA2ui.Dynamic` spec, and resolves it against the composer's allowlist.

  ## Why a small request and not the whole spec

  `AshA2ui.Dynamic.spec_schema/1` is the full DSL vocabulary — forms,
  contexts, nested forms, `via` delegates — and the resources' descriptions
  list every system attribute. That is far more than a ~27B model should be
  asked to fill in, and most of it (forms, row actions) has no business in a
  read-only chat. So the model names *what* to show and *how* (a table, a
  calendar, a board) with a handful of options, and this module writes the
  spec from a curated catalogue: per source, the columns worth showing, the
  read action, the date fields a calendar places by and the enumerated
  attribute a board's lanes split on.

  The spec it writes is then resolved exactly as any composed spec is
  (`AshA2ui.Dynamic.resolve/2`): the allowlist, the parser, the compile-time
  verifiers, the composed-board cell cap. A request this module cannot turn
  into a spec comes back as short reasons the model can act on. A spec the
  server refuses is this module's own mistake, not the model's: the model is
  told, in plain words, that the view could not be built, and the verifier's
  messages go to the log (structural names only), never to the chat.

  ## Days

  `window` names local days the way the read tools do
  (`AshEnterprise.Assistant.Lookups.Support.days/1`): `today`, `tomorrow`,
  `this_week`, `next_week`, a weekday (the coming one), a date or a date
  range (or a span counted from now, `next_7_days`, `last_30_days`). The
  model names the day; the server works out the date, in the display zone.
  A calendar opens on those days (`query_state`: the window's anchor, at
  day, week or month granularity to fit them); a table is cut to the window
  by a range filter on the source's date field, set in its initial query
  state and shown as the table's own from/to controls. An events
  table over `today`, `tomorrow`, `this_week` or `upcoming` keeps the
  calendar event's windowed read action instead, so the spec alone says
  which rows it shows. A window is never part of the spec's own text.

  ## Read-only, as the person

  No spec written here has a form, a row action, a button or a bulk action,
  so a composed surface can only show rows; `approved/1` holds every resolved
  spec, written here or read back from a pin, to the parts this module writes
  (`parts/0`) and refuses the rest. It is built with the person as actor
  (`authorize?: true`): the rows are the ones their policies allow, decided
  when the surface is built and again on every refresh.

  ## Structural only

  The spec carries resource, field, read-action and lane names from the
  catalogue below — never text from the request. The model's title is shown
  in the chat; a pinned app's title is derived from the spec
  (`structural_title/1`), so a stored spec quotes nothing.
  """

  require Logger

  alias AshEnterprise.Agents.MorningBrief
  alias AshEnterprise.Assistant.Lookups.Support
  alias AshEnterprise.Assistant.ReplyDraft
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Canonical.{CalendarEvent, Conversation, Message, Person, Task}
  alias AshEnterprise.Platform.LocalTime

  @displays ~w(table calendar board)
  @table_windows ~w(today tomorrow this_week upcoming)

  @catalogue %{
    "events" => %{
      resource: CalendarEvent,
      label: "Calendar events",
      columns: ~w(title when location organizer_label status attendee_count),
      default: ~w(title when location organizer_label),
      read: "read",
      windows: Map.new(@table_windows, &{&1, &1}),
      dates: {"starts_at", "ends_at"},
      lanes: ~w(status),
      sort: {"starts_at", "asc"},
      sortable: ~w(starts_at)
    },
    "tasks" => %{
      resource: Task,
      label: "Tasks",
      columns: ~w(title due_at status source),
      default: ~w(title due_at status),
      read: "mine",
      dates: {"due_at", nil},
      labels: %{"due_at" => "Due"},
      lanes: ~w(status),
      statuses: ~w(open done cancelled),
      sort: {"due_at", "asc"},
      sortable: ~w(due_at)
    },
    "conversations" => %{
      resource: Conversation,
      label: "Conversations",
      columns: ~w(subject latest_message last_activity message_count kind_label),
      default: ~w(subject latest_message last_activity message_count),
      read: "read",
      sources: %{"gmail" => "gmail", "slack" => "slack"},
      lanes: ~w(kind),
      sort: {"last_message_at", "desc"},
      sortable: ~w(last_message_at message_count)
    },
    "messages" => %{
      resource: Message,
      label: "Messages",
      columns: ~w(sent sender_label preview direction),
      default: ~w(sent sender_label preview),
      read: "read",
      dates: {"sent_at", nil},
      lanes: ~w(direction),
      sort: {"sent_at", "desc"},
      sortable: ~w(sent_at)
    },
    "people" => %{
      resource: Person,
      label: "People",
      columns:
        ~w(label email next_event conversation_count sent_message_count organized_event_count),
      default: ~w(label email next_event conversation_count),
      read: "read",
      # Addresses are sealed: searched and sorted by name only.
      search: ~w(name),
      sort: {"name", "asc"},
      sortable: ~w(name conversation_count sent_message_count)
    },
    "briefs" => %{
      resource: MorningBrief,
      label: "Morning briefs",
      columns: ~w(brief_date headline status summary),
      default: ~w(brief_date headline status),
      read: "read",
      dates: {"brief_date", nil},
      lanes: ~w(status),
      sort: {"brief_date", "desc"},
      sortable: ~w(brief_date)
    },
    "approvals" => %{
      resource: HumanTask,
      label: "Approvals",
      columns: ~w(name subject_label waiting_since status due_at),
      default: ~w(name subject_label waiting_since),
      read: "awaiting_me",
      dates: {"due_at", nil},
      labels: %{"due_at" => "Due", "subject_label" => "Subject"},
      lanes: ~w(status),
      sort: nil,
      sortable: []
    },
    # Not offered by compose_surface (its `show` list is its own): what the
    # `stalled_reviews` tool puts on screen, the stalled-reviews surface's read.
    "stalled_reviews" => %{
      resource: HumanTask,
      label: "Stalled reviews",
      columns: ~w(name subject_label waiting_since status assignee_label due_at),
      default: ~w(name subject_label waiting_since assignee_label),
      read: "stalled",
      dates: {"due_at", nil},
      labels: %{
        "due_at" => "Due",
        "subject_label" => "Subject",
        "assignee_label" => "Claimed by"
      },
      lanes: ~w(status),
      sort: nil,
      sortable: []
    },
    "drafts" => %{
      resource: ReplyDraft,
      label: "Reply drafts",
      columns: ~w(conversation_subject body created_on),
      default: ~w(conversation_subject body created_on),
      labels: %{"conversation_subject" => "Conversation", "created_on" => "Drafted"},
      read: "mine",
      sort: {"created_on", "desc"},
      sortable: ~w(created_on)
    }
  }

  @sources @catalogue |> Map.keys() |> Enum.sort()

  @typedoc """
  A composed surface, ready to build as the person (`build_opts/2`: with the
  calendar window or table range its days set, `query_state`). `covers` is
  those days as text, for telling the model what is shown.
  """
  @type composed :: %{
          request: map(),
          spec: map(),
          surface: AshA2ui.Dynamic.Surface.t(),
          query_state: map() | nil,
          covers: String.t() | nil,
          title: String.t(),
          notes: [String.t()]
        }

  @doc "What the compose tool can show, in the order its schema lists them."
  @spec sources() :: [String.t()]
  def sources, do: @sources

  @doc "The displays a surface may use."
  @spec displays() :: [String.t()]
  def displays, do: @displays

  @doc """
  The resources a composed spec may name: the host allowlist, keyed by the
  composer's source names. Configuration, never input.
  """
  @spec allowlist() :: %{String.t() => module()}
  def allowlist do
    @catalogue
    |> Map.new(fn {name, entry} -> {name, entry.resource} end)
    |> AshA2ui.Dynamic.allowlist()
  end

  @doc """
  Composes `request` (the tool's arguments, string or atom keys) into a
  resolved surface: `{:ok, composed}` or `{:error, [reason]}`.

  `opts`: `:surface_id` (default: a fresh one).
  """
  @spec compose(map(), keyword()) :: {:ok, composed()} | {:error, [String.t()]}
  def compose(request, opts \\ []) do
    request = normalize(request)

    with {:ok, entry} <- source(request),
         {:ok, display} <- display(request),
         {:ok, days} <- days(request),
         {:ok, spec, query_state, notes} <- spec(request, entry, display, days),
         {:ok, surface} <- resolve(spec, opts) do
      covers = covers(days)

      {:ok,
       %{
         request: request,
         spec: spec,
         surface: surface,
         query_state: query_state,
         covers: covers,
         title: request["title"] || heading(spec["title"], covers),
         notes: notes
       }}
    end
  end

  @doc """
  The `AshA2ui.Dynamic.build_surface/2` options for `composed`: `opts` (the
  person's `:actor` and `:tenant`) plus the query state its days set.
  """
  @spec build_opts(composed(), keyword()) :: keyword()
  def build_opts(%{query_state: nil}, opts), do: opts
  def build_opts(%{query_state: state}, opts), do: Keyword.put(opts, :query_state, state)

  @doc """
  Resolves a stored spec (`AshA2ui.Dynamic.serialize/1` form) again, against
  the allowlist as it is now. `{:ok, surface}` or `{:error, [reason]}`.
  """
  @spec reload(String.t(), keyword()) ::
          {:ok, AshA2ui.Dynamic.Surface.t()} | {:error, [String.t()]}
  def reload(serialized, opts \\ []) when is_binary(serialized) do
    resolve_opts = Keyword.put(Keyword.take(opts, [:surface_id]), :allowlist, allowlist())

    case AshA2ui.Dynamic.deserialize(serialized, resolve_opts) do
      {:ok, surface} -> approved(surface)
      {:error, errors} -> {:error, AshA2ui.Dynamic.Error.messages(errors)}
    end
  end

  # What a composed view may have, by where it sits in its spec: the parts this module
  # writes, and nothing else. A list under a path is walked item by item. `approved/1`
  # refuses every other part, so a part the spec vocabulary gains is refused until it is
  # listed here.
  @parts %{
    [] => ~w(resource title components queries fields),
    ["components"] =>
      ~w(kind name display fields read_action query date_field end_date_field granularity
         row_layout sections),
    ["components", "row_layout"] => ~w(title meta),
    ["components", "sections"] => ~w(scope_by values labels),
    ["queries"] => ~w(name page_size presets default_preset default_sort sortable search_fields
         range_filters),
    ["queries", "presets"] => ~w(name filter),
    ["fields"] => ~w(name label format)
  }

  # The kinds of component and the displays of a table it may have.
  @kinds ~w(table)
  @table_displays ~w(list calendar board)

  # The parts a composed view does not have, refused on purpose, each with what the
  # person is told (nil: the plain "it has ..., which composed views do not have").
  # `approved/1` refuses a part this does not name too; the list is the record that
  # each one was weighed.
  @refused %{
    [] => %{
      "actions" => "it declares actions",
      "contexts" => "it picks records through a context, which composed views do not use",
      "layout" => nil,
      "document_pane" => "it shows a document pane",
      "page_header" => "it has a page header",
      "actions_from" => "it takes its actions from a declared surface",
      "recipe" => nil,
      "bindings" => nil
    },
    ["components"] => %{
      "row_actions" => "it has row actions",
      "primary_action" => "it has a main action on its rows",
      "create_action" => "it has a form",
      "update_action" => "it has a form",
      "groups" => "it has a form",
      "nested_forms" => "it has a form",
      "context" => "it picks records through a context, which composed views do not use",
      "context_filter" => "it picks records through a context, which composed views do not use",
      "require_context" => "it picks records through a context, which composed views do not use",
      "select_context" => "it picks records through a context, which composed views do not use",
      "resource" => "it reads another resource in a table",
      "source" => "it reads a source",
      "label" => nil,
      "section" => nil,
      "section_note" => nil,
      "heading" => nil,
      "description" => nil,
      "footer_note" => nil,
      "footer_link" => nil,
      "hide_empty" => nil,
      "granularities" => nil,
      "columns" => nil,
      "row_field" => nil,
      "column_field" => nil,
      "cell_field" => nil,
      "cell_mark" => nil,
      "cell_evidence" => nil,
      "cell_assurance" => nil,
      "cell_disagreement" => nil,
      "cell_receipt" => nil,
      "cell_sign" => nil,
      # What charts, reports, tapes and log tails draw from a source.
      "type" => nil,
      "x" => nil,
      "y" => nil,
      "band" => nil,
      "rules" => nil,
      "events" => nil,
      "params" => nil,
      "param_placeholders" => nil,
      "window" => nil,
      "live_end" => nil,
      "limit" => nil,
      "follow" => nil
    },
    ["components", "row_layout"] =>
      Map.new(
        ~w(badge badge_text badge_tones badge_help trailing expand leading expand_label group_by
           group_subtitle group_icon receipt mark evidence assurance disagreement columns),
        &{&1, nil}
      ),
    ["components", "sections"] => %{
      "source" => "it reads another resource for its lanes",
      "read_action" => "it reads another resource for its lanes",
      "label" => nil,
      "value" => nil,
      "sort" => nil,
      "limit" => nil,
      "swimlanes_by" => nil,
      "swimlane_values" => nil,
      "swimlane_labels" => nil,
      "swimlane_tones" => nil
    },
    ["queries"] =>
      Map.new(~w(filters hidden_filters preset_picker apply_on_change max_page_size), &{&1, nil}),
    ["queries", "presets"] => %{
      "read_action" => nil,
      "calendar_anchor" => nil
    },
    ["fields"] =>
      %{
        "field_action" => "it has a button on a field",
        "field_action_visible" => "it has a button on a field",
        "widget" => "it has a form"
      }
      |> Map.merge(
        Map.new(
          ~w(order hidden source relationship option_label option_value option_sort option_limit
             option_search link links link_label link_url download pairs steps review receipt mark
             evidence assurance disagreement note hide_label empty_text badge_text badge_tones
             badge_help),
          &{&1, nil}
        )
      )
  }

  @refused_kinds %{
    "form" => "it has a form",
    "report" => "it runs a report",
    "detail" => nil,
    "chart" => nil,
    "tree" => nil,
    "graph" => nil,
    "diff" => nil,
    "log_tail" => nil,
    "tape" => nil,
    "receipt" => nil
  }

  @refused_displays ~w(rows cards compact timeline matrix)

  @doc """
  What a composed view may have and what it is refused on purpose, by where each part
  sits in its spec (`[]` is the spec itself, `["components"]` each component, and so
  on): `%{allowed: %{path => [key]}, refused: %{path => [key]}, kinds: ..., displays: ...}`.
  """
  @spec parts() :: map()
  def parts do
    %{
      allowed: @parts,
      refused: Map.new(@refused, fn {path, keys} -> {path, Map.keys(keys)} end),
      kinds: %{allowed: @kinds, refused: Map.keys(@refused_kinds)},
      displays: %{allowed: @table_displays, refused: @refused_displays}
    }
  end

  @doc """
  A resolved surface, if it is one this module could have written: it has only the
  parts a composed view may have (`parts/0`), so it shows rows and does nothing else,
  and it reads them through the catalogue's own read actions. `{:ok, surface}` or
  `{:error, [reason]}`.

  A stored spec is text that may have been written by anything able to call the pin
  action, so resolving is not enough: any other part could put an operation on the
  page that nobody declared for a composed view, and one reading through another read
  action would show rows the catalogue never offered. The parts are held to a list of
  what is allowed, not a list of what is refused, so a part the spec vocabulary gains
  later is refused until it is allowed here.
  """
  @spec approved(AshA2ui.Dynamic.Surface.t()) ::
          {:ok, AshA2ui.Dynamic.Surface.t()} | {:error, [String.t()]}
  def approved(%AshA2ui.Dynamic.Surface{} = surface) do
    view = AshA2ui.ResolvedView.resolve(surface.dsl_state)

    case Enum.uniq(unlisted_parts(surface.spec, []) ++ unapproved_reads(view)) do
      [] -> {:ok, surface}
      reasons -> {:error, Enum.map(reasons, &("This view cannot be shown: " <> &1 <> "."))}
    end
  end

  # Every part of the spec under `path` that is not listed for it, walking the
  # parts that are.
  defp unlisted_parts(%{} = node, path) do
    Enum.flat_map(node, fn {key, value} ->
      if key in Map.get(@parts, path, []),
        do: value_refusals(path, key, value) ++ nested_parts(value, path ++ [key]),
        else: [refusal(path, key)]
    end)
  end

  defp unlisted_parts(_leaf, _path), do: []

  defp nested_parts(value, path) when is_map_key(@parts, path),
    do: value |> List.wrap() |> Enum.flat_map(&unlisted_parts(&1, path))

  defp nested_parts(_value, _path), do: []

  defp value_refusals(["components"], "kind", kind) when kind not in @kinds,
    do: [Map.get(@refused_kinds, kind) || "it has a #{kind}, which composed views do not show"]

  defp value_refusals(["components"], "display", display)
       when not is_nil(display) and display not in @table_displays,
       do: ["it shows rows as #{display}, which composed views do not use"]

  defp value_refusals(_path, _key, _value), do: []

  defp refusal(path, key) do
    case @refused |> Map.get(path, %{}) |> Map.get(key) do
      nil -> "it has #{Enum.join(path ++ [key], ".")}, which composed views do not have"
      reason -> reason
    end
  end

  # Every read a table can make: its own, each query preset's (a preset may switch
  # the read), and a resource-sourced sections block's, each held to the catalogue
  # reads of the resource it reads (a related table names its own).
  defp unapproved_reads(view) do
    view.tables
    |> Enum.flat_map(&table_reads(&1, view.resource))
    |> Enum.uniq()
    |> Enum.flat_map(fn {resource, read} ->
      if to_string(read) in approved_reads(resource),
        do: [],
        else: ["it reads through #{read || "the primary read"}, which composed views do not use"]
    end)
  end

  defp table_reads(table, view_resource) do
    resource = table.resource || view_resource
    presets = if table.query, do: table.query.presets, else: []

    [{resource, table.read_action}] ++
      for(%{read_action: read} <- presets, not is_nil(read), do: {resource, read}) ++
      section_reads(table.sections)
  end

  defp section_reads(%{source: source, read_action: read}) when not is_nil(source),
    do: [{source, read}]

  defp section_reads(_sections), do: []

  # The read actions the catalogue reads a resource through.
  defp approved_reads(resource) do
    Enum.flat_map(@catalogue, fn
      {_name, %{resource: ^resource} = entry} ->
        [entry.read] ++
          Map.values(Map.get(entry, :windows, %{})) ++ Map.values(Map.get(entry, :sources, %{}))

      _other ->
        []
    end)
  end

  @doc "A title for a spec, from its structure only (for a pinned app)."
  @spec structural_title(map()) :: String.t()
  def structural_title(%{"show" => show} = request) do
    label = @catalogue |> Map.fetch!(show) |> Map.fetch!(:label)

    [label, display_label(request["display"]), window_label(request["window"])]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  # -- the request --------------------------------------------------------------

  # String keys, trimmed strings, blanks dropped, so a request compares and
  # stores the same whichever way it arrived.
  defp normalize(request) do
    request
    |> Map.new(fn {key, value} -> {to_string(key), clean(value)} end)
    |> Map.reject(fn {_key, value} -> value in [nil, "", []] end)
    |> Map.take(~w(show display columns window status channel group_by title))
  end

  defp clean(value) when is_binary(value), do: String.trim(value)
  defp clean(value) when is_atom(value) and not is_nil(value), do: Atom.to_string(value)
  defp clean(values) when is_list(values), do: values |> Enum.map(&clean/1) |> Enum.uniq()
  defp clean(value), do: value

  defp source(%{"show" => show}) do
    case Map.fetch(@catalogue, show) do
      {:ok, entry} -> {:ok, entry}
      :error -> {:error, ["show must be one of: #{Enum.join(@sources, ", ")}"]}
    end
  end

  defp source(_request), do: {:error, ["show is required: #{Enum.join(@sources, ", ")}"]}

  defp display(request) do
    display = Map.get(request, "display", "table")

    if display in @displays,
      do: {:ok, display},
      else: {:error, ["display must be one of: #{Enum.join(@displays, ", ")}"]}
  end

  # The local days the window names, or nil: no window, or one measured from
  # now (`upcoming`, `next_7_days`), which the windowed read or the calendar's
  # own default covers.
  defp days(%{"window" => window}) do
    case Support.days(window) do
      {:ok, first, last} -> {:ok, {first, last}}
      :not_days -> {:ok, nil}
      :none -> {:ok, nil}
      {:error, message} -> {:error, ["window: " <> message]}
    end
  end

  defp days(_request), do: {:ok, nil}

  # -- writing the spec -----------------------------------------------------------

  defp spec(request, entry, display, days) do
    {columns, notes} = columns(request, entry)

    with {:ok, component, query, query_state, notes} <-
           component(display, request, entry, columns, days, notes) do
      spec =
        %{
          "resource" => request["show"],
          "title" => structural_title(Map.put(request, "display", display)),
          "components" => [component],
          "queries" => [query]
        }
        |> put_present("fields", field_overrides(entry, columns))

      {:ok, spec, query_state, notes}
    end
  end

  defp columns(request, entry) do
    asked = List.wrap(request["columns"])
    {known, unknown} = Enum.split_with(asked, &(&1 in entry.columns))

    notes =
      if unknown == [],
        do: [],
        else: [
          "ignored unknown columns #{Enum.join(unknown, ", ")}; " <>
            "#{request["show"]} has #{Enum.join(entry.columns, ", ")}"
        ]

    {if(known == [], do: entry.default, else: Enum.take(known, 6)), notes}
  end

  defp component("calendar", request, entry, columns, days, notes) do
    case Map.get(entry, :dates) do
      {date_field, end_field} ->
        component =
          %{
            "kind" => "table",
            "display" => "calendar",
            "fields" => columns,
            "read_action" => read_action(request, entry),
            "date_field" => date_field,
            "granularity" => granularity(days, request["window"], request["show"]),
            "query" => "rows"
          }
          |> put_present("end_date_field", end_field)

        query = %{"name" => "rows", "page_size" => 100} |> with_filter(request, entry)
        {:ok, component, query, anchor(days), notes}

      nil ->
        {:error, ["#{request["show"]} have no date to place on a calendar; use a table"]}
    end
  end

  defp component("board", request, entry, columns, _days, notes) do
    lanes = Map.get(entry, :lanes, [])
    lane = request["group_by"] || List.first(lanes)

    cond do
      lanes == [] ->
        {:error, ["#{request["show"]} have nothing to split into board lanes; use a table"]}

      lane not in lanes ->
        {:error, ["a #{request["show"]} board splits by #{Enum.join(lanes, ", ")}"]}

      true ->
        values = lane_values(entry, lane, request)
        [title | meta] = columns

        component = %{
          "kind" => "table",
          # A board is headed by its component's name.
          "name" => request["show"],
          "display" => "board",
          "fields" => columns,
          "read_action" => read_action(request, entry),
          "query" => "rows",
          "row_layout" => %{"title" => title, "meta" => Enum.take(meta, 3)},
          "sections" => %{
            "scope_by" => lane,
            "values" => values,
            "labels" => Map.new(values, &{&1, humanize(&1)})
          }
        }

        query = %{"name" => "rows", "page_size" => 10} |> with_sort(entry)
        {:ok, component, query, nil, notes}
    end
  end

  defp component("table", request, entry, columns, _days, notes) do
    {read, range, notes} = table_read(request, entry, notes)

    component = %{
      "kind" => "table",
      "fields" => columns,
      "read_action" => read,
      "query" => "rows"
    }

    query =
      %{"name" => "rows", "page_size" => 25}
      |> with_sort(entry)
      |> with_filter(request, entry)
      |> put_present("search_fields", Map.get(entry, :search))
      |> put_present("range_filters", range_field(range))

    {:ok, component, query, ranges(range), notes}
  end

  # How a table is cut to the request's window: `{read, range, notes}`, the
  # range `{field, from, to}` (or nil) set in the table's initial query state.
  # An events table over a named window reads through the event's windowed
  # read action; any other table with a date field is cut by a range on it,
  # over the same bounds the read tools use (`Support.window/1`, already
  # validated by `days/1`); a source without a date is not cut at all.
  defp table_read(%{"window" => window} = request, entry, notes) do
    windowed = Map.get(entry, :windows, %{})

    cond do
      Map.has_key?(windowed, window) ->
        {Map.fetch!(windowed, window), nil, notes}

      Map.has_key?(entry, :dates) ->
        {date_field, _end_field} = entry.dates
        {:ok, bounds} = Support.window(window)
        {read_action(request, entry), range_bounds(entry.resource, date_field, bounds), notes}

      true ->
        {read_action(request, entry), nil,
         notes ++ ["#{request["show"]} have no date to cut by a window; showing all of them"]}
    end
  end

  defp table_read(request, entry, notes), do: {read_action(request, entry), nil, notes}

  # Inclusive bounds the range filter casts to the field's type, from the
  # window's UTC bounds (`to` exclusive): local dates for a date field; for a
  # datetime, its first and last second written with the display zone's
  # offset, so the table's from/to controls read as local times.
  defp range_bounds(resource, field, {from, to}) do
    last = DateTime.add(to, -1, :second)

    if datetime?(resource, field),
      do: {field, local_iso(from), local_iso(last)},
      else: {field, local_date(from), local_date(last)}
  end

  defp local_date(utc), do: utc |> LocalTime.to_local() |> DateTime.to_date() |> Date.to_iso8601()

  defp local_iso(utc),
    do: utc |> LocalTime.to_local() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp range_field(nil), do: nil
  defp range_field({field, _from, _to}), do: [field]

  defp ranges(nil), do: nil

  defp ranges({field, from, to}),
    do: %{"ranges" => %{field => %{"from" => from, "to" => to}}}

  # A calendar opens on the window holding the first of the request's days.
  defp anchor(nil), do: nil
  defp anchor({first, _last}), do: %{"window" => %{"anchor" => Date.to_iso8601(first)}}

  # Conversations by channel go through the Gmail and Slack read actions.
  defp read_action(%{"channel" => channel}, %{sources: sources} = entry),
    do: Map.get(sources, channel, entry.read)

  defp read_action(_request, entry), do: entry.read

  # Tasks by status: a preset the table opens on (`any` shows them all).
  defp with_filter(query, %{"status" => status}, %{statuses: statuses})
       when status in ["open", "done", "cancelled"] do
    if status in statuses do
      Map.merge(query, %{
        "presets" => [%{"name" => status, "filter" => %{"status" => status}}],
        "default_preset" => status
      })
    else
      query
    end
  end

  defp with_filter(query, _request, _entry), do: query

  defp with_sort(query, %{sort: {field, direction}, sortable: sortable}) do
    query
    |> Map.put("default_sort", [%{"field" => field, "direction" => direction}])
    |> Map.put("sortable", sortable)
  end

  defp with_sort(query, _entry), do: query

  defp lane_values(%{statuses: statuses}, "status", %{"status" => status})
       when status in ["open", "done", "cancelled"],
       do: if(status in statuses, do: [status], else: statuses)

  defp lane_values(entry, lane, _request) do
    entry.resource
    |> Ash.Resource.Info.attribute(String.to_existing_atom(lane))
    |> enum_values()
    |> Enum.map(&to_string/1)
    |> Enum.take(AshA2ui.Dynamic.max_composed_cells())
  end

  defp enum_values(%{constraints: constraints}), do: Keyword.get(constraints, :one_of, [])

  # Labels from the catalogue, and datetime columns shown as dates rather
  # than raw timestamps.
  defp field_overrides(entry, columns) do
    labels = Map.get(entry, :labels, %{})

    columns
    |> Enum.flat_map(fn column ->
      override =
        %{}
        |> put_present("label", labels[column])
        |> put_present("format", if(datetime?(entry.resource, column), do: "date"))

      if override == %{}, do: [], else: [Map.put(override, "name", column)]
    end)
    |> case do
      [] -> nil
      overrides -> overrides
    end
  end

  defp datetime?(resource, column) do
    case Ash.Resource.Info.attribute(resource, String.to_existing_atom(column)) do
      %{type: type} -> type in [Ash.Type.UtcDatetimeUsec, Ash.Type.UtcDatetime, Ash.Type.DateTime]
      nil -> false
    end
  end

  # A day calendar for one day, a week for up to seven (the week holding the
  # first: `this_week` is a rolling seven days, a calendar week is not), a
  # month for more. Without days, by the window's name or the source.
  defp granularity({first, first}, _window, _source), do: "day"

  defp granularity({first, last}, _window, _source),
    do: if(Date.diff(last, first) < 7, do: "week", else: "month")

  defp granularity(nil, window, _source) when window in ["next_7_days", "upcoming"], do: "week"
  defp granularity(nil, _window, "events"), do: "week"
  defp granularity(nil, _window, _source), do: "month"

  # The spec is written here from the catalogue, so a refusal is this
  # module's bug, not something the model can fix by rewording: the model
  # hears that the view could not be built; the verifier's messages (resource,
  # field and query names only) go to the log.
  defp resolve(spec, opts) do
    resolve_opts = Keyword.put(Keyword.take(opts, [:surface_id]), :allowlist, allowlist())

    with {:ok, surface} <- AshA2ui.Dynamic.resolve(spec, resolve_opts),
         {:ok, surface} <- approved(surface) do
      {:ok, surface}
    else
      {:error, errors} ->
        Logger.warning(
          "assistant composer: a written spec was refused: " <> Enum.join(messages(errors), "; ")
        )

        {:error,
         [
           "that view could not be built; try another display, or answer from the " <>
             "read tools instead"
         ]}
    end
  end

  defp messages([%AshA2ui.Dynamic.Error{} | _] = errors),
    do: AshA2ui.Dynamic.Error.messages(errors)

  defp messages(reasons), do: reasons

  # -- labels ------------------------------------------------------------------------

  defp display_label("calendar"), do: "calendar"
  defp display_label("board"), do: "board"
  defp display_label(_table), do: nil

  defp window_label(nil), do: nil

  defp window_label(window) when window in @table_windows,
    do: humanize(window) |> String.downcase()

  defp window_label(_other), do: nil

  defp humanize(value), do: value |> String.replace("_", " ") |> String.capitalize()

  # The days a window covers, as the chat reads them: "Mon 19 Oct", or
  # "Mon 19 Oct to Sun 25 Oct".
  defp covers(nil), do: nil
  defp covers({first, first}), do: LocalTime.day(first)
  defp covers({first, last}), do: "#{LocalTime.day(first)} to #{LocalTime.day(last)}"

  defp heading(title, nil), do: title
  defp heading(title, covers), do: "#{title} · #{covers}"

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
