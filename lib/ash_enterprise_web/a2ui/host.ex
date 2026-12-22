defmodule AshEnterpriseWeb.A2ui.Host do
  @moduledoc """
  Hosts an A2UI surface inside a LiveView that is not otherwise an A2UI
  LiveView.

  `AshA2ui.LiveRenderer` is the batteries-included transport and is what
  `AshEnterpriseWeb.A2uiLive` uses: one surface, chosen at compile time, for the
  whole module. `AshEnterpriseWeb.AgentLive` cannot use it, for two reasons that
  are both structural rather than stylistic:

    * it does not know which surface it will show until somebody asks, and
    * the surface it shows may be one the helper agent *composed*, which is an
      `%AshA2ui.Dynamic.Surface{}` rather than a UI module — a shape
      `LiveRenderer` has no way to take.

  So this is the small amount of `LiveRenderer` that AgentLive needs, written
  over both shapes. It deliberately does **not** reach for `LiveRenderer`'s
  `surface_fn`/`data_model_fn` options, which are documented there as test seams
  that applications must not rely on.

  ## What a presentation is

  A `%Presentation{}` names one surface and everything needed to keep it live:
  which topics to listen on, the last `/query` state the client was sent so
  a background refresh re-runs the viewer's current search and page rather than
  resetting them, and what the person has in hand (`AshA2ui.Refresh`), so that a
  refresh writes the rows and leaves an open form, dialog or panel as they left it.

  Surface *contexts* are not tracked. No surface in this application declares
  one, and carrying state for a feature nothing uses would be untested code that
  looks load-bearing. `AshA2ui.LiveRenderer` does track them, and is the thing to
  copy from if a context surface ever needs hosting here.
  """

  import Phoenix.LiveView, only: [push_event: 3]

  require Logger

  alias AshEnterprise.Channels
  alias AshEnterprise.Surfaces
  alias AshEnterpriseWeb.Locale

  @messages_event "a2ui:messages"
  @refresh_message {:ash_a2ui_host, :refresh}
  @debounce_ms 150

  defmodule Presentation do
    @moduledoc "One hosted surface: what it is, what it listens to, and where the client got to."

    @enforce_keys [:kind, :surface, :title]
    defstruct [
      :kind,
      :surface,
      :title,
      :subtitle,
      topics: [],
      query_state: nil,
      held: AshA2ui.Refresh.new()
    ]

    @type t :: %__MODULE__{
            kind: :declared | :dynamic,
            surface: module() | struct(),
            title: String.t(),
            subtitle: String.t() | nil,
            topics: [String.t()],
            query_state: map() | nil,
            held: AshA2ui.Refresh.t()
          }
  end

  @doc "A presentation of one of the declared surfaces from the registry, for a viewer in `tenant`."
  @spec declared(map(), Ash.UUID.t() | nil) :: Presentation.t()
  def declared(surface, tenant) do
    %Presentation{
      kind: :declared,
      surface: surface.ui,
      title: Surfaces.translate(surface.label),
      subtitle: Surfaces.translate(surface.blurb),
      topics: Surfaces.topics(surface, tenant)
    }
  end

  @doc """
  A presentation of a surface the agent composed, for a viewer in `tenant`.

  Its topics come from the resource it was composed over, exactly as a declared
  surface's do — an ad-hoc table over a resource that publishes is live for the
  same reason and by the same mechanism. Nothing about being composed at runtime
  makes a surface less able to update itself.
  """
  @spec dynamic(struct(), String.t(), Ash.UUID.t() | nil) :: Presentation.t()
  def dynamic(%{} = surface, title, tenant) do
    %Presentation{
      kind: :dynamic,
      surface: surface,
      title: title,
      subtitle: "Composed for this request. Every name in it was checked against the schema.",
      topics: Surfaces.topics(surface.resource, tenant)
    }
  end

  @doc """
  Subscribes to the presentation's topics and pushes the surface to the client.

  Returns the presentation with its `/query` state recorded, so the caller can
  hold it in an assign.
  """
  @spec present(Phoenix.LiveView.Socket.t(), Presentation.t(), keyword()) ::
          {Phoenix.LiveView.Socket.t(), Presentation.t()}
  def present(socket, %Presentation{} = presentation, opts) do
    Enum.each(presentation.topics, &Phoenix.PubSub.subscribe(AshEnterprise.PubSub, &1))

    messages = build_surface(presentation, l10n(opts, socket))
    presentation = %{presentation | held: AshA2ui.Refresh.track(AshA2ui.Refresh.new(), messages)}

    {push_messages(socket, messages), track_query(presentation, messages)}
  end

  @doc """
  Unsubscribes from a presentation's topics.

  Called before presenting a different surface. Without it, asking for three
  surfaces in a row leaves the LiveView subscribed to all three, and a write to
  any of them refreshes a surface nobody is looking at.
  """
  @spec dismiss(Presentation.t() | nil) :: :ok
  def dismiss(nil), do: :ok

  def dismiss(%Presentation{topics: topics}) do
    Enum.each(topics, &Phoenix.PubSub.unsubscribe(AshEnterprise.PubSub, &1))
  end

  @doc """
  Reads the rows again and pushes what changed, carrying the client's current
  query state.

  This is a *data-only* refresh: the surface's components are already on the
  client and do not change. It writes what the server owns, path by path, and
  never what the person holds: an open form, a dialog, a selection, the search
  they are typing (`AshA2ui.Refresh`).
  """
  @spec refresh(Phoenix.LiveView.Socket.t(), Presentation.t(), keyword()) ::
          {Phoenix.LiveView.Socket.t(), Presentation.t()}
  def refresh(socket, %Presentation{} = presentation, opts) do
    opts = with_query_state(l10n(opts, socket), presentation)
    model = build_data_model(presentation, opts)

    {messages, held} =
      AshA2ui.Refresh.messages(presentation.surface, [model], presentation.held, opts)

    {push_messages(socket, messages), %{presentation | held: held}}
  end

  @doc """
  A reference link activated in a hosted surface (`"a2ui:open_surface"`):
  navigates to the deep link built server-side from the configured
  `open_surface_url`, exactly as `AshA2ui.LiveRenderer` does — never a
  client-supplied href.
  """
  @spec open_surface(map(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  def open_surface(args, socket),
    do:
      AshA2ui.LiveRenderer.handle_open_surface(
        %{open_surface: nil, open_surface_url: nil},
        args,
        socket
      )

  @doc """
  Routes a renderer message (the `"a2ui:message"` event: a `callAgentFunction` calling
  `ashAction`) through the right handler and pushes the follow-up messages, the
  `agentFunctionResponse` last.

  Never invokes an Ash action directly: the handler is what enforces the
  row-action allowlist, `visible_when`, and the error contract that puts
  validation messages on the reserved `/errors/<field>` paths.
  """
  @spec handle_action(Phoenix.LiveView.Socket.t(), Presentation.t(), map(), keyword()) ::
          {Phoenix.LiveView.Socket.t(), Presentation.t()}
  def handle_action(socket, %Presentation{kind: :declared} = presentation, message, opts) do
    presentation.surface
    |> act(message, l10n(opts, socket))
    |> apply_action_result(socket, presentation, message)
  end

  def handle_action(socket, %Presentation{kind: :dynamic} = presentation, message, opts) do
    presentation.surface
    |> AshA2ui.Dynamic.handle_action(message, l10n(opts, socket))
    |> apply_action_result(socket, presentation, message)
  end

  @doc """
  Runs a renderer message on a declared surface through the action handler, and
  adds the channels' result and blocked reason to the `/ui/feedback` it writes (and to
  the function call's response)
  (`AshEnterprise.Channels`): the same answer ACP gives for the same act. It is the
  `action_fn` of every surface page (`AshA2ui.LiveRenderer`), generated or hand-written,
  so no page writes feedback without them.

  A static page, whose `ui` is not a DSL module (a guide's is its journey,
  `AshEnterpriseWeb.GuideLive`), declares no actions: the renderer's errors and
  function responses are handled as on any page, and anything else is refused with
  no messages. A composed page's `ui` is the DSL state it resolved to
  (`AshEnterprise.Explore.Page`), and it acts as a declared one does.
  """
  @spec act(module() | term(), map(), keyword()) :: {:ok | :error, [map()]}
  def act(ui, message, opts)
      when not is_atom(ui) and not (is_map(ui) and is_map_key(ui, [:a2ui])) do
    case message do
      %{"error" => _error} ->
        AshA2ui.ActionHandler.handle(ui, message, opts)

      %{"rendererFunctionResponse" => _response} ->
        AshA2ui.ActionHandler.handle(ui, message, opts)

      _call_or_event ->
        Logger.warning("Refused an A2UI message on a static page: it declares no actions.")
        {:error, []}
    end
  end

  def act(ui, message, opts) do
    {status, messages} = handled = AshA2ui.ActionHandler.handle(ui, message, opts)
    {result, blocked} = Channels.outcome(handled, Channels.message_target(ui, message))
    {status, Channels.annotate_feedback(messages, result, blocked)}
  end

  @doc """
  Schedules a debounced refresh, coalescing a burst of notifications into one.

  Returns `{:already_scheduled, socket}` when a refresh is already pending, so
  the caller does not stack timers. The message to expect back is
  `refresh_message/0`.
  """
  @spec schedule_refresh(boolean()) :: :scheduled | :already_scheduled
  def schedule_refresh(true), do: :already_scheduled

  def schedule_refresh(false) do
    Process.send_after(self(), @refresh_message, @debounce_ms)
    :scheduled
  end

  @doc "The message `schedule_refresh/1` sends back when the debounce window closes."
  @spec refresh_message() :: term()
  def refresh_message, do: @refresh_message

  # --- internals --------------------------------------------------------------

  defp build_surface(%Presentation{kind: :declared, surface: ui}, opts),
    do: AshA2ui.Info.build_surface(ui, opts)

  defp build_surface(%Presentation{kind: :dynamic, surface: surface}, opts),
    do: AshA2ui.Dynamic.build_surface(surface, opts)

  defp build_data_model(%Presentation{kind: :declared, surface: ui}, opts),
    do: AshA2ui.Info.build_data_model(ui, opts)

  defp build_data_model(%Presentation{kind: :dynamic, surface: surface}, opts),
    do: AshA2ui.Dynamic.build_data_model(surface, opts)

  defp apply_action_result({result, messages}, socket, presentation, message)
       when result in [:ok, :error] do
    presentation = %{
      presentation
      | held: AshA2ui.Refresh.track(presentation.held, messages, message)
    }

    {push_messages(socket, messages), track_query(presentation, messages)}
  end

  # The viewer's locale, explicit on every build, refresh and action.
  defp l10n(opts, socket), do: opts ++ Locale.a2ui_opts(socket.assigns[:locale])

  defp push_messages(socket, messages),
    do: push_event(socket, @messages_event, %{messages: messages})

  defp with_query_state(opts, %Presentation{query_state: nil}), do: opts

  defp with_query_state(opts, %Presentation{query_state: state}),
    do: [{:query_state, state} | opts]

  # The client's `/query` state, read back out of whatever was last pushed to
  # it. Mirrors `AshA2ui.LiveRenderer`'s tracking: the full data model carries it
  # under "query", an action follow-up updates that path directly, and a v1.0
  # surface inlines it in `createSurface`.
  defp track_query(presentation, messages) do
    state =
      Enum.reduce(messages, presentation.query_state, fn
        %{"updateDataModel" => %{"path" => "/query", "value" => value}}, _acc
        when is_map(value) ->
          value

        %{"updateDataModel" => %{"path" => "/", "value" => %{"query" => value}}}, _acc
        when is_map(value) ->
          value

        %{"createSurface" => %{"dataModel" => %{"query" => value}}}, _acc when is_map(value) ->
          value

        _message, acc ->
          acc
      end)

    %{presentation | query_state: state}
  end
end
