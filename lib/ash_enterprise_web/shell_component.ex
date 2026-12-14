defmodule AshEnterpriseWeb.ShellComponent do
  @moduledoc """
  The shell of every page (`AshA2ui.Shell.Component`: ctrl+p, ctrl+k), whose launcher also
  finds a record by its reference: a licence number, a person's email, a run id.

  Typing in ctrl+k narrows the surfaces at once, as it always did. The text is also looked
  up as a reference (`AshEnterprise.Surfaces.Search`, as the viewer), and the records it
  names are listed under the surfaces. Choosing one opens its deep link, which authorizes
  it again.

  Typing never waits for the lookup. It is read in a task, once typing has paused for
  150 ms, and text under three characters is not looked up. Enter before the answer opens
  the record, when the answer is one record and no surface matched.

  A record or a surface the viewer may not read is not listed and not mentioned. A surface
  they may open but that could not be searched is named, so a failure never reads as "no
  such record".

  Everything else is the package's component, called as it is.
  """

  # GAP: the launcher lists no records (lukegalea/ash_a2ui#146; docs/UPSTREAM-EXCEPTIONS.md).

  use AshEnterpriseWeb, :live_component

  alias AshA2ui.Shell.Component
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Search

  @pause 150
  @shortest 3
  @per_surface 5
  @most 8

  # The rows this module adds: their section names the header's id, `<id>-records`.
  @section "records"

  # `looked_up` is the text being looked up or whose records are listed; `records` is nil
  # until it is answered; `enter?` is an Enter that came before the answer.
  @nothing [looked_up: nil, records: nil, enter?: false]

  @impl true
  def mount(socket) do
    {:ok, socket} = Component.mount(socket)
    {:ok, assign(socket, @nothing)}
  end

  @impl true
  defdelegate update(assigns, socket), to: Component

  @impl true
  defdelegate render(assigns), to: Component

  @impl true
  def handle_event("shell:run", params, socket) do
    if early?(params["query"], socket.assigns),
      do: {:noreply, assign(socket, :enter?, true)},
      else: pass_on("shell:run", params, socket)
  end

  def handle_event(event, params, socket), do: pass_on(event, params, socket)

  defp pass_on(event, params, socket) do
    {:noreply, socket} = Component.handle_event(event, params, socket)
    {:noreply, socket |> look_up(reference(socket.assigns)) |> with_records()}
  end

  # Nothing is listed yet, and this very text is being looked up.
  defp early?(query, assigns),
    do:
      assigns.looked_up != nil and assigns.records == nil and assigns.items == [] and
        query in [nil, assigns.query]

  # The text to look up, if it can be a reference.
  defp reference(%{open?: true, mode: :launcher, query: query}) do
    text = String.trim(query)
    if String.length(text) >= @shortest and not String.starts_with?(text, "/"), do: text
  end

  defp reference(_assigns), do: nil

  defp look_up(%{assigns: %{looked_up: text}} = socket, text), do: socket

  defp look_up(socket, text) do
    socket = socket |> cancel_async(:pause) |> assign(@nothing) |> assign(:looked_up, text)
    if text, do: start_async(socket, :pause, fn -> Process.sleep(@pause) end), else: socket
  end

  # The next key cancels a pause, never a read: that would drop its database connection.
  # The answer to a text that has changed since is not used.
  @impl true
  def handle_async(:pause, {:ok, _slept}, %{assigns: %{looked_up: text}} = socket)
      when is_binary(text) do
    actor = socket.assigns.context.actor
    read = fn -> {text, Search.find(text, actor, limit: @per_surface)} end
    {:noreply, start_async(socket, :records, read)}
  end

  def handle_async(:pause, _cancelled, socket), do: {:noreply, socket}

  def handle_async(:records, {:ok, {text, found}}, %{assigns: %{looked_up: text}} = socket) do
    socket = socket |> assign(:records, rows(text, found)) |> with_records()

    case socket.assigns do
      %{enter?: true, items: [%{action: {:invoke, _record}}]} ->
        Component.handle_event("shell:choose", %{"index" => 0}, socket)

      _listed ->
        {:noreply, assign(socket, :enter?, false)}
    end
  end

  def handle_async(:records, {:ok, _changed_since}, socket), do: {:noreply, socket}

  def handle_async(:records, {:exit, _reason}, socket) do
    failed = row(gettext("Records could not be searched. Try again."), nil, :none)
    {:noreply, socket |> assign(records: [failed], enter?: false) |> with_records()}
  end

  # The component writes its own rows on every key: ours follow them.
  defp with_records(%{assigns: %{items: items, records: records}} = socket),
    do: assign(socket, :items, Enum.reject(items, &(&1[:section] == @section)) ++ (records || []))

  defp rows(text, %{hits: hits, failed: failed}) do
    locale = Gettext.get_locale(AshEnterpriseWeb.Gettext)

    records =
      for %{surface: surface, id: id, field: field} <- Enum.take(hits, @most) do
        label = Surfaces.translate(surface.label)
        matched = gettext("matched on %{field}", field: Labels.field(field, locale))
        entry = %{"id" => Atom.to_string(surface.key), "title" => label}

        row(text, "#{label} · #{matched}", {:invoke, {:open_surface, entry, {:record, id}}})
      end

    case failed do
      [] -> records
      _some -> records ++ [row(not_searched(failed), nil, :none)]
    end
  end

  defp not_searched(surfaces) do
    gettext("Could not search %{surfaces}. Try again, or open it and search there.",
      surfaces: Enum.map_join(surfaces, ", ", &Surfaces.translate(&1.label))
    )
  end

  defp row(label, detail, action),
    do: %{
      label: label,
      detail: detail,
      action: action,
      group: gettext("Records"),
      section: @section
    }
end
