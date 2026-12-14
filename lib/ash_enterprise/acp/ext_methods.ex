defmodule AshEnterprise.Acp.ExtMethods do
  @moduledoc """
  `AshAcp.ExtMethods` for this application's ACP server: the three `ash` extension
  methods (`priv/acp_schema/ash_ext.json` in ash_acp), so a client such as
  amber can list surfaces, open one directly — a record selected, no model
  turn — and act on it, all as the session's actor.

  | Method | What it does |
  |---|---|
  | `_ash/surfaces/list` | The registry's A2UI surfaces whose door is open for the actor and whose resource they may read (`Ash.can?`) |
  | `_ash/surface/open` | Builds the surface (`AshA2ui.Info.build_surface/2`); with a `recordId`, the record selected through `AshEnterprise.Surfaces.Records` (door, authorized read, context selection — "not found" for anything else). Recorded in the session store, so `session/load` re-emits it, with a one-line `opened <surface>` transcript entry. Built in the catalog the client renders (`_meta.a2uiClientCapabilities`, `AshEnterprise.Surfaces.ClientCatalog`): basic for a client without the admin catalog; for one that renders neither, no surface and a `fallback` saying where the view is on the web |
  | `_a2ui/action` | Runs the A2UI 1.0 `callAgentFunction` (an `ashAction` call) through `AshA2ui.ActionHandler` as the session actor. An action that runs an Ash action (`submit_form`, `invoke`, `bulk_invoke`, `edit_cell`) asks first (`{:request_permission, spec}` → `AshEnterprise.Acp.Approvals`) when that action's effects declaration says so (`AshEnterprise.Acp.asks_first?/2`); everything else (query, select, search, prompt, report, export) runs at once. Answers `applied` only when the action succeeded, `denied` when an approval was declined, and `failed` (with a `{kind, message}` error) when policy refused it, its input was invalid or it errored; and, beside it, the channels' `result` (`applied`, `pending`, `declined`, `forbidden`, `invalid`, `failed`) and, for a blocked act, its `blockedReason` (`AshEnterprise.Channels`) |

  Nothing here bypasses policy: every build and action runs with the actor
  and `authorize?: true`, and a client-supplied surface or record id is only a
  request — the same doors and reads the web applies decide what it gets.
  Shred is unreachable: the erasure surface's ACP UI
  (`AshEnterpriseWeb.A2ui.ErasureReadOnlyUI`) carries no action that could ask
  for it.
  """

  @behaviour AshAcp.ExtMethods

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Acp
  alias AshEnterprise.Acp.SessionStore
  alias AshEnterprise.Channels
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.ClientCatalog
  alias AshEnterprise.Surfaces.Layers
  alias AshEnterprise.Surfaces.Records

  require Logger

  @list "_ash/surfaces/list"
  @open "_ash/surface/open"
  @action "_a2ui/action"

  @impl true
  def methods, do: [@list, @open, @action]

  @impl true
  def capabilities(ctx) do
    case actor(ctx) do
      nil -> %{}
      actor -> %{"surfaces" => entries(actor)}
    end
  rescue
    # The handshake must not depend on an optional index (an unseeded node has
    # no operator to list surfaces for).
    _error -> %{}
  end

  @impl true
  def handle(@list, _params, ctx), do: {:ok, %{"surfaces" => entries(actor(ctx))}}

  def handle(@open, %{"surface" => surface} = params, %{session: session} = ctx)
      when is_binary(surface) and not is_nil(session) do
    actor = actor(ctx)

    with {:ok, entry, ui, opts} <- open(surface, params["recordId"], params["query"], actor) do
      case params |> ClientCatalog.capabilities() |> ClientCatalog.build_opts() do
        {:ok, catalog} ->
          opts = opts ++ catalog
          messages = build(ui, opts, actor)
          SessionStore.put_surface(ctx.session_id, {ui, opts})
          SessionStore.append_message(session, :agent, "opened #{entry.label}")
          {:ok, %{"surfaceId" => surface_id(messages, ui), "a2ui" => messages}}

        # A client that renders none of the catalogs gets no surface and is
        # told where the view is instead (`ClientCatalog.fallback/2`).
        :fallback ->
          {:ok,
           %{
             "surfaceId" => Atom.to_string(entry.key),
             "a2ui" => [],
             "fallback" => ClientCatalog.fallback(entry.label, entry.path)
           }}
      end
    end
  end

  def handle(@open, _params, _ctx),
    do: {:error, -32_602, "#{@open} needs a sessionId and a surface"}

  def handle(@action, %{"surfaceId" => surface_id, "action" => action}, %{session: session} = ctx)
      when is_binary(surface_id) and is_map(action) and not is_nil(session) do
    actor = actor(ctx)

    with {:ok, entry, ui} <- acting_surface(surface_id, actor),
         {:ok, name, context} <- parse_action(action) do
      built = built_with(ctx.session_id, ui)
      act(entry, {ui, built}, action, name, context, actor, ctx.permission, ctx[:denied_by])
    end
  end

  def handle(@action, _params, _ctx),
    do: {:error, -32_602, "#{@action} needs a sessionId, a surfaceId and an action"}

  def handle(method, _params, _ctx), do: {:error, -32_601, "unknown method #{method}"}

  # -- _ash/surfaces/list -------------------------------------------------------

  @doc """
  The surfaces `actor` may open, as `SurfaceEntry` maps: the registry's
  `Surfaces.openable/1` (an open door, over a resource the actor may read).

  `:acp` (the default) keeps those with an A2UI UI, which is all a client
  without a browser can draw. `:web` keeps them all: the web also serves
  the hand-written pages (the agent, flights, time travel). Both come from
  the one list, so a surface either transport refuses is in neither.

  A client gets the registry's groups. The web's list is ctrl+k's, so it is
  in the launcher's groups (`AshEnterprise.Surfaces.Layers`), as `/app` is.
  """
  @spec entries(term(), :acp | :web) :: [map()]
  def entries(actor, transport \\ :acp)
  def entries(nil, _transport), do: []

  def entries(actor, transport) do
    for {group, surface} <- listed(Surfaces.openable(actor), transport) do
      %{
        "id" => Atom.to_string(surface.key),
        "title" => surface.label,
        "description" => surface.blurb,
        "group" => group,
        # Every surface opens as a list; these also open one record.
        "recordScoped" => false,
        "records" => not is_nil(surface.context)
      }
    end
  end

  defp listed(surfaces, :web) do
    for %{label: group, surfaces: surfaces} <- Layers.group(surfaces),
        surface <- surfaces,
        do: {group, surface}
  end

  defp listed(surfaces, :acp) do
    groups = Map.new(Surfaces.groups(), &{&1.key, &1.label})

    for surface <- surfaces,
        Surfaces.acp_ui(surface),
        do: {Map.fetch!(groups, surface.group), surface}
  end

  # -- _ash/surface/open --------------------------------------------------------

  defp open(key, record_id, query, actor) when is_binary(record_id) and record_id != "" do
    case Records.open(key, record_id, actor) do
      {:ok, %{surface: entry, context_state: state}} ->
        {:ok, entry, Surfaces.acp_ui(entry), [context_state: state] ++ query_opts(query)}

      {:error, {:no_detail, _entry}} ->
        open(key, nil, query, actor)

      {:error, error} ->
        open_error(error)
    end
  end

  defp open(key, _no_record, query, actor) do
    case Records.surface_for(key, actor) do
      {:ok, entry} ->
        case Surfaces.acp_ui(entry) do
          nil ->
            {:error, -32_602,
             "#{entry.label} has no surface to show here; it is at #{entry.path}"}

          ui ->
            {:ok, entry, ui, query_opts(query)}
        end

      {:error, error} ->
        open_error(error)
    end
  end

  defp open_error({:no_surface, _key} = error), do: {:error, -32_602, Records.message(error)}
  defp open_error(error), do: {:error, -32_002, Records.message(error)}

  defp query_opts(query) when is_map(query) and map_size(query) > 0, do: [query_state: query]
  defp query_opts(_none), do: []

  defp build(ui, opts, actor) do
    AshA2ui.Info.build_surface(
      ui,
      [actor: actor, tenant: ActorContext.tenant(actor)] ++ opts ++ l10n(actor)
    )
  end

  # The session's person's locale, explicit: ACP carries no `Accept-Language`.
  defp l10n(actor),
    do: AshEnterpriseWeb.Locale.a2ui_opts(AshEnterpriseWeb.Locale.for_actor(actor))

  defp surface_id(messages, ui) do
    Enum.find_value(messages, fn
      %{"createSurface" => %{"surfaceId" => id}} -> id
      _other -> nil
    end) || Macro.underscore(inspect(ui))
  end

  # -- _a2ui/action -------------------------------------------------------------

  # The surface an action names, found in the registry by its A2UI surface id
  # and behind its door: a client cannot act on a surface it could not open.
  defp acting_surface(surface_id, actor) do
    found =
      Enum.find_value(Surfaces.all(), fn entry ->
        ui = Surfaces.acp_ui(entry)

        if ui && AshA2ui.ResolvedView.resolve(ui, []).surface_id == surface_id,
          do: {entry, ui}
      end)

    case found do
      {entry, ui} ->
        if Surfaces.open?(entry, actor),
          do: {:ok, entry, ui},
          else:
            {:error, -32_002, Records.message({:door_closed, "#{entry.label} is closed to you."})}

      nil ->
        {:error, -32_602, "unknown surfaceId #{inspect(surface_id)}"}
    end
  end

  # The catalog the session's surface was built with, when the action is on
  # that surface (`_ash/surface/open` records it), so its updates match.
  defp built_with(session_id, ui) do
    case SessionStore.surface_for(session_id) do
      {^ui, opts} -> Keyword.take(opts, [:catalog])
      _other -> []
    end
  end

  # The renderer's message: a `callAgentFunction` calling `ashAction`. A plain
  # `action` event is no door onto a surface (`AshA2ui.ActionHandler` refuses it).
  defp parse_action(message) do
    case A2uiMessage.parse(message) do
      {:ok, name, context} ->
        {:ok, name, context}

      :error ->
        {:error, -32_602, "action must be an A2UI 1.0 callAgentFunction calling ashAction"}
    end
  end

  # An action whose effects declaration asks first (`Acp.asks_first?/2`)
  # asks, and runs on the second call; anything else runs at once. The spec
  # names the exact call — resource, action, the form's values, the tenant
  # and, for an update or destroy, the record as the actor reads it — so
  # ash_acp checks it with `Ash.can/3` before anyone is asked, and a write
  # policy refuses never reaches the person.
  defp act(entry, {ui, _built} = held, action, name, context, actor, nil, _by) do
    with {resource, action_name} when not is_nil(action_name) <- target(ui, name, context),
         true <- Acp.asks_first?(resource, action_name) do
      {:request_permission,
       %{
         title: "#{humanize(action_name)} · #{entry.label}",
         inputs: inputs(resource, action_name, context),
         record: record(resource, action_name, context["recordId"], actor),
         tenant: ActorContext.tenant(actor),
         resource: resource,
         action: action_name,
         # A click the person confirms, not a request kept anywhere
         # (`AshEnterprise.Acp.Approvals`).
         click: entry.label
       }}
    else
      _runs_at_once -> run(held, action, target(ui, name, context), actor)
    end
  end

  # Refused by policy up front: a failed write, not a declined one.
  defp act(_entry, _ui, _action, _name, _context, _actor, :denied, :policy),
    do: {:ok, answer(AshAcp.ExtMethods.action_failed(:forbidden), :forbidden)}

  defp act(_entry, _ui, _action, _name, _context, _actor, :denied, _by),
    do: {:ok, answer(%{"outcome" => "denied", "a2ui" => []}, Channels.declined())}

  defp act(_entry, {ui, _built} = held, action, name, context, actor, _approved, _by),
    do: run(held, action, target(ui, name, context), actor)

  # The answer carries the channels' result and blocked reason beside the wire's own
  # `outcome` (`AshEnterprise.Channels`), computed from the same handler outcome the
  # web's `/ui/feedback` is.
  defp run({ui, built}, action, target, actor) do
    handled =
      AshA2ui.ActionHandler.handle(
        ui,
        action,
        [actor: actor, tenant: ActorContext.tenant(actor)] ++ built ++ l10n(actor)
      )

    {result, blocked} = Channels.outcome(handled, target)

    case handled do
      {:ok, messages} ->
        {:ok,
         Channels.annotate_answer(%{"outcome" => "applied", "a2ui" => messages}, result, blocked)}

      {:error, messages} ->
        {:ok,
         Channels.annotate_answer(
           AshAcp.ExtMethods.action_failed(failure_kind(messages), messages),
           result,
           blocked
         )}
    end
  end

  defp answer(answer, result),
    do: Channels.annotate_answer(answer, result, Channels.blocked_reason(result))

  # The input the run passes, as `AshA2ui.ActionHandler` builds it: the
  # form's values, and a generic row action's `record_id` argument.
  defp inputs(resource, action_name, context) do
    values = if is_map(context["values"]), do: context["values"], else: %{}
    action = action_name && Ash.Resource.Info.action(resource, action_name)

    case {action, context["recordId"]} do
      {%{type: :action, arguments: arguments}, id} when is_binary(id) ->
        if Enum.any?(arguments, &(&1.name == :record_id)),
          do: Map.put(values, "record_id", id),
          else: values

      _other ->
        values
    end
  end

  # The record an update or destroy will change, read as the actor (nil when
  # they cannot read it, or for any other action): ash_acp judges a row-scoped
  # write against it, and skips the up-front check without one.
  defp record(resource, action_name, id, actor)
       when is_binary(id) and id != "" and not is_nil(action_name) do
    case Ash.Resource.Info.action(resource, action_name) do
      %{type: type} when type in [:update, :destroy] ->
        case Ash.get(resource, id, actor: actor, tenant: ActorContext.tenant(actor)) do
          {:ok, record} -> record
          {:error, _not_found_or_forbidden} -> nil
        end

      _other ->
        nil
    end
  end

  defp record(_resource, _action_name, _id, _actor), do: nil

  @doc false
  # The kind a failed action's messages say it failed with
  # (`AshEnterprise.Channels.failure_kind/1`, which both channels read).
  @spec failure_kind([map()]) :: :forbidden | :invalid | :error
  defdelegate failure_kind(messages), to: Channels

  defp target(ui, name, context), do: Channels.target(ui, name, context)

  defp humanize(name), do: name |> to_string() |> String.replace("_", " ") |> String.capitalize()

  # The session's actor; a session-less call (a capabilities index at
  # `initialize`) runs as the deployment's operator, exactly as a new session
  # would (`AshEnterprise.Acp.SessionStore.create/1`).
  defp actor(%{actor: nil}), do: Acp.system_actor() |> with_context()
  defp actor(%{actor: actor}), do: with_context(actor)

  # `for_actor/1` returns an attached context as-is and builds one otherwise.
  # One that cannot be read ends the call, and the client is not told what failed.
  defp with_context(%{__struct__: _} = user) do
    ActorContext.attach(user, ActorContext.for_actor(user))
  rescue
    error in AshPlatform.Security.ActorContext.Unavailable ->
      Logger.error("AshEnterprise.Acp: " <> Exception.message(error))
      reraise AshEnterprise.Acp.TryAgain, [], __STACKTRACE__
  end

  defp with_context(actor), do: actor
end
