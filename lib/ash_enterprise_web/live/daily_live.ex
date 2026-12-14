defmodule AshEnterpriseWeb.DailyLive do
  @moduledoc """
  The daily-loop and operator surfaces:
  Today, Calendar, Inbox, Slack, People, Approvals, Accounts & syncs and
  Erasure scopes, at `/app/<name>`. (Calendar reads through time, so it is its
  own module: `AshEnterpriseWeb.DailyLive.Calendar`.)

  Each page is one `AshA2ui.LiveRenderer` over a surface in
  `lib/ash_enterprise_web/a2ui/` — the same UI module the ACP server serves
  (`AshEnterprise.Acp.Surfaces`), so the web and the terminal show the same
  rows under the same policies. What this module adds is host chrome, and
  only where the surface cannot say it itself:

    * **Reports run on arrival.** A `:report` component renders empty until
      something dispatches its `"report"` action; Today's agenda and pulse are
      the page, so the host dispatches them through `AshA2ui.ActionHandler`
      once the surface has bootstrapped (and again after every action, so the
      pulse never lags a decision) — the same path a Run click takes, as the
      signed-in actor, off the LiveView process.
    * **Why an inbox is empty.** Inbox and Slack carry a callout naming which
      kind of empty it is — held back by the zone gate (ADR 0042), nothing
      admitted yet for a linked account, or no account linked
      (`AshEnterprise.Canonical.Admission`). It disappears once there is mail.
    * **Compose today's brief.** Today offers a Compose button while the
      signed-in person has no brief for the day (the brief table has no row
      to hang the action on until one exists). The click runs
      `MorningBrief.compose_today` as them, off the LiveView process; the new
      brief reaches the table through the resource's PubSub refresh, and the
      process's compose and decision steps do the same. One brief per day:
      the button does not come back once there is one.
  """

  defmodule Surface do
    @moduledoc false

    defmacro __using__(opts) do
      ui = Keyword.fetch!(opts, :ui)
      reports = Keyword.get(opts, :reports, [])
      charts = Keyword.get(opts, :charts, [])
      inbox = Keyword.get(opts, :inbox)
      compose_brief? = Keyword.get(opts, :compose_brief?, false)
      # A second surface under the first, for whoever its flag is on for.
      {extra_flag, extra_ui} = Keyword.get(opts, :extra, {nil, nil})
      surfaces = if extra_ui, do: [extra: [ui: extra_ui]], else: []

      quote do
        use AshA2ui.LiveRenderer,
          action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
          locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
          gettext_backend: {AshEnterpriseWeb.Gettext, "ash_a2ui"},
          ui: unquote(ui),
          surfaces: unquote(surfaces),
          deep_link: true,
          actor_fn: &__MODULE__.actor/1,
          tenant_fn: &__MODULE__.tenant/1,
          pubsub: [
            module: AshEnterprise.PubSub,
            topics: AshEnterprise.Surfaces.topics(unquote(ui))
          ]

        alias AshEnterprise.Security.ActorContext
        alias AshEnterpriseWeb.DailyLive

        @daily_reports unquote(reports)
        @daily_charts unquote(charts)
        @daily_inbox unquote(inbox)
        @daily_compose_brief unquote(compose_brief?)
        @daily_extra unquote(extra_flag)

        def actor(socket), do: DailyLive.actor(socket)
        def tenant(socket), do: ActorContext.tenant(socket.assigns[:current_user])

        @impl true
        def mount(params, session, socket) do
          socket = DailyLive.mount_extra(socket, @daily_extra)

          {:ok, socket} =
            AshA2ui.LiveRenderer.mount(config(socket), params, session, socket)

          {:ok,
           socket
           |> DailyLive.mount_inbox_notice(@daily_inbox)
           |> DailyLive.mount_brief_prompt(@daily_compose_brief)}
        end

        @impl true
        def handle_async(:ash_a2ui_surface, result, socket) do
          {:noreply, socket} =
            AshA2ui.LiveRenderer.handle_async(
              config(socket),
              :ash_a2ui_surface,
              result,
              socket
            )

          {:noreply, DailyLive.run_actions(socket, unquote(ui), @daily_reports, @daily_charts)}
        end

        def handle_async({:ash_a2ui_surface, _name} = key, result, socket),
          do: AshA2ui.LiveRenderer.handle_async(config(socket), key, result, socket)

        def handle_async(:daily_reports, result, socket),
          do: {:noreply, DailyLive.push_reports(socket, result)}

        def handle_async(:daily_inbox_notice, result, socket),
          do: {:noreply, DailyLive.put_inbox_notice(socket, result)}

        def handle_async(:daily_brief_prompt, result, socket),
          do: {:noreply, DailyLive.put_brief_prompt(socket, result)}

        def handle_async(:daily_compose_brief, result, socket) do
          {:noreply,
           socket
           |> DailyLive.composed_brief(result)
           |> DailyLive.run_actions(unquote(ui), @daily_reports, @daily_charts)}
        end

        @impl true
        def handle_event("a2ui:message", message, socket) do
          {:noreply, socket} =
            AshA2ui.LiveRenderer.handle_message(config(socket), message, socket)

          {:noreply, DailyLive.run_actions(socket, unquote(ui), @daily_reports, @daily_charts)}
        end

        # A reference link: the renderer navigates to the deep link, which
        # re-authorizes the record (`AshEnterpriseWeb.RecordController`).
        def handle_event("a2ui:open_surface", args, socket),
          do: AshA2ui.LiveRenderer.handle_open_surface(config(socket), args, socket)

        # Only Today offers it; the action itself is authorized as the actor. Chosen when
        # the module compiles, so each surface's clause has one body.
        if @daily_compose_brief do
          def handle_event("compose_brief", _params, socket),
            do: {:noreply, DailyLive.compose_brief(socket)}
        else
          def handle_event("compose_brief", _params, socket), do: {:noreply, socket}
        end

        @impl true
        def handle_params(params, uri, socket),
          do: AshA2ui.LiveRenderer.handle_params(config(socket), params, uri, socket)

        @impl true
        def handle_info(message, socket),
          do: AshA2ui.LiveRenderer.handle_notification(config(socket), message, socket)

        @impl true
        def render(assigns), do: DailyLive.page(assigns)

        defp config(%{assigns: %{daily_extra: nil}}),
          do: %{__ash_a2ui_config__() | surfaces: []}

        defp config(_socket), do: __ash_a2ui_config__()
      end
    end
  end

  use Phoenix.Component

  require Logger

  import AshEnterpriseWeb.CoreComponents, only: [button: 1]
  import AshEnterpriseWeb.StatusComponents, only: [status_message: 1]

  import Phoenix.LiveView,
    only: [connected?: 1, push_event: 3, put_flash: 3, start_async: 3]

  alias AshEnterprise.Agents.Actions.ComposeToday
  alias AshEnterprise.Agents.MorningBrief
  alias AshEnterprise.Canonical.{Admission, Conversation}
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Flags
  alias AshEnterprise.Integration.LinkedAccount
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Security.ActorContext
  alias AshEnterpriseWeb.{Layouts, Locale}

  @doc false
  def page(assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
      <.status_message id="inbox-notice" show={@inbox_notice != nil} kind={:warning}>
        {@inbox_notice}
      </.status_message>
      <.status_message id="brief-prompt" show={@brief_prompt != nil} kind={:info}>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <span>No morning brief yet today.</span>
          <.button
            id="compose-brief"
            phx-click="compose_brief"
            variant="primary"
            size="sm"
            disabled={@brief_prompt == :composing}
          >
            {if @brief_prompt == :composing, do: "Composing…", else: "Compose today's brief"}
          </.button>
        </div>
      </.status_message>
      {AshA2ui.LiveRenderer.surface_container(assigns)}
      <div :if={@daily_extra} class="mt-8">
        <AshA2ui.LiveRenderer.surface_container id="daily-extra" surface={@daily_extra} />
      </div>
    </Layouts.app>
    """
  end

  @doc false
  # The signed-in person. With a second surface also the language they read in: its rows are
  # sentences, made in a task that has no locale of its own.
  def actor(%{assigns: %{daily_extra: id}} = socket) when is_binary(id),
    do: Labels.put_locale(socket.assigns[:current_user], Locale.live_locale(socket))

  def actor(socket), do: socket.assigns[:current_user]

  @doc false
  # The id of the page's second surface when its flag is on for the person, else nil. Asked
  # once: what the flag hides is a place on the page, and its rows are read as the person.
  def mount_extra(socket, nil), do: assign(socket, :daily_extra, nil)

  def mount_extra(socket, flag) do
    on? = Flags.enabled?(ActorContext.for_actor(socket.assigns[:current_user]), flag)
    [%{surface_id: id}] = socket.view.__ash_a2ui_config__().surfaces
    assign(socket, :daily_extra, if(on?, do: id))
  end

  @doc false
  # Dispatches every report through the handler, off the LiveView process
  # (zero jank: the LiveView coordinates, it does not read).
  # The reports and charts that run on arrival, over one async: the same
  # action-handler path a Run click takes, as the actor, with no renderer
  # waiting on the response.
  def run_actions(socket, _ui, [], []), do: socket

  def run_actions(socket, ui, reports, charts) do
    opts =
      [actor: socket.assigns.ash_a2ui_actor, tenant: socket.assigns.ash_a2ui_tenant] ++
        AshEnterpriseWeb.Locale.a2ui_opts(socket.assigns[:locale])

    start_async(socket, :daily_reports, fn ->
      Enum.flat_map(reports, &report_messages(ui, &1, opts)) ++
        Enum.flat_map(charts, &chart_messages(ui, &1, opts))
    end)
  end

  # The "report" call a Run click sends, handled as the actor. Both outcomes
  # carry messages worth pushing (rows, or the error feedback); the
  # agentFunctionResponse is dropped because no renderer call is waiting on it.
  defp report_messages(ui, name, opts) do
    message =
      AshEnterprise.A2uiMessage.ash_action(ui, "report", %{
        "component" => to_string(name),
        "params" => %{}
      })

    {_ok_or_error, messages} = AshA2ui.ActionHandler.handle(ui, message, opts)
    Enum.reject(messages, &Map.has_key?(&1, "agentFunctionResponse"))
  end

  # The "chart" call a chart's Run button sends; the chart element binds its
  # points to the reserved path the response writes.
  defp chart_messages(ui, name, opts) do
    message =
      AshEnterprise.A2uiMessage.ash_action(ui, "chart", %{
        "component" => to_string(name),
        "params" => %{}
      })

    {_ok_or_error, messages} = AshA2ui.ActionHandler.handle(ui, message, opts)
    Enum.reject(messages, &Map.has_key?(&1, "agentFunctionResponse"))
  end

  @doc false
  def push_reports(socket, {:ok, []}), do: socket

  def push_reports(socket, {:ok, messages}),
    do: push_event(socket, "a2ui:messages", %{messages: messages})

  # A failed report read is a missing section, not a crashed page.
  def push_reports(socket, {:exit, _reason}), do: socket

  @doc false
  def mount_brief_prompt(socket, false), do: assign(socket, :brief_prompt, nil)

  def mount_brief_prompt(socket, true) do
    socket = assign(socket, :brief_prompt, nil)

    if connected?(socket) do
      opts = actor_opts(socket)
      start_async(socket, :daily_brief_prompt, fn -> brief_prompt(opts) end)
    else
      socket
    end
  end

  @doc """
  `:compose` when the actor has no morning brief for today on the display
  zone's clock, else nil. Read as the actor.
  """
  def brief_prompt(opts) do
    case ComposeToday.existing(LocalTime.today(), opts[:actor], opts) do
      {:ok, nil} -> :compose
      _brief_or_unreadable -> nil
    end
  end

  @doc false
  def put_brief_prompt(socket, {:ok, prompt}), do: assign(socket, :brief_prompt, prompt)
  def put_brief_prompt(socket, {:exit, _reason}), do: socket

  @doc false
  # One compose in flight: a second click while composing (or after) is a
  # no-op here, and the action's one-per-day identity refuses it anyway.
  def compose_brief(%{assigns: %{brief_prompt: :compose}} = socket) do
    opts = actor_opts(socket)

    socket
    |> assign(:brief_prompt, :composing)
    |> start_async(:daily_compose_brief, fn -> MorningBrief.compose_today(opts) end)
  end

  def compose_brief(socket), do: socket

  @doc false
  def composed_brief(socket, {:ok, {:ok, _status_line}}) do
    socket
    |> assign(:brief_prompt, nil)
    |> put_flash(:info, "Composing today's brief — it will wait for your approval here.")
  end

  def composed_brief(socket, {:ok, {:error, error}}) do
    message =
      case Ash.Error.to_error_class(error) do
        %Ash.Error.Forbidden{} ->
          "You are not allowed to compose a morning brief."

        class ->
          Logger.error("compose_today failed: #{Exception.message(class)}")
          "Today's brief could not be composed — the server log says why."
      end

    socket
    |> assign(:brief_prompt, :compose)
    |> put_flash(:error, message)
  end

  def composed_brief(socket, {:exit, _reason}) do
    socket
    |> assign(:brief_prompt, :compose)
    |> put_flash(:error, "Today's brief could not be composed. Try again.")
  end

  defp actor_opts(socket),
    do: [actor: socket.assigns.ash_a2ui_actor, tenant: socket.assigns.ash_a2ui_tenant]

  @doc false
  def mount_inbox_notice(socket, nil), do: assign(socket, :inbox_notice, nil)

  def mount_inbox_notice(socket, system) do
    socket = assign(socket, :inbox_notice, nil)

    if connected?(socket) do
      actor = socket.assigns[:current_user]
      opts = [actor: actor, tenant: ActorContext.tenant(actor)]
      start_async(socket, :daily_inbox_notice, fn -> inbox_notice(system, opts) end)
    else
      socket
    end
  end

  @doc false
  def put_inbox_notice(socket, {:ok, notice}), do: assign(socket, :inbox_notice, notice)
  def put_inbox_notice(socket, {:exit, _reason}), do: socket

  @doc """
  The callout an inbox page shows, or nil when it has conversations to show.
  Reads as the actor: their conversation count for the vertical and whether
  they have an active linked account for it.
  """
  def inbox_notice(system, opts) do
    count =
      Conversation
      |> Ash.Query.for_read(system, %{}, opts)
      |> Ash.count(opts)

    case count do
      {:ok, 0} ->
        linked? =
          match?(
            {:ok, [_ | _]},
            LinkedAccount.for_operation(Admission.integration(system), nil, opts)
          )

        Admission.empty_message(system, linked?)

      _has_mail_or_unreadable ->
        nil
    end
  end

  defmodule Today do
    @moduledoc "`/app/today` — the day: latest morning brief, today's agenda, the pulse."
    use AshEnterpriseWeb.DailyLive.Surface,
      ui: AshEnterpriseWeb.A2ui.TodayUI,
      reports: [:agenda, :pulse],
      charts: [:pulse_chart],
      compose_brief?: true
  end

  # Calendar (`/app/calendar`) has its own module, for time travel:
  # `AshEnterpriseWeb.DailyLive.Calendar`, in calendar_live.ex.

  defmodule Inbox do
    @moduledoc "`/app/inbox` — Gmail threads from the canonical model."
    use AshEnterpriseWeb.DailyLive.Surface, ui: AshEnterpriseWeb.A2ui.InboxUI, inbox: :gmail
  end

  defmodule Slack do
    @moduledoc "`/app/slack` — Slack conversations from the canonical model."
    use AshEnterpriseWeb.DailyLive.Surface, ui: AshEnterpriseWeb.A2ui.SlackUI, inbox: :slack
  end

  defmodule People do
    @moduledoc "`/app/people` — the canonical people directory and a person's events."
    use AshEnterpriseWeb.DailyLive.Surface, ui: AshEnterpriseWeb.A2ui.PeopleUI
  end

  defmodule ActionItems do
    @moduledoc "`/app/action-items` — the person's action items as a board, and the process tasks waiting on them."
    use AshEnterpriseWeb.DailyLive.Surface, ui: AshEnterpriseWeb.A2ui.ActionItemsUI
  end

  defmodule Approvals do
    @moduledoc """
    `/app/approvals` — the human tasks waiting on the signed-in person and, behind the
    `ont_proposals` flag, the proposals that wait for a decision wherever they are kept.
    """
    use AshEnterpriseWeb.DailyLive.Surface,
      ui: AshEnterpriseWeb.A2ui.ApprovalsUI,
      extra: {"ont_proposals", AshEnterpriseWeb.A2ui.ProposalsUI}
  end

  defmodule Accounts do
    @moduledoc "`/app/accounts` — linked accounts and their sync health."
    use AshEnterpriseWeb.DailyLive.Surface, ui: AshEnterpriseWeb.A2ui.AccountsUI
  end

  defmodule Erasure do
    @moduledoc "`/app/erasure` — erasure scopes, with the typed-confirmation shred. Operator only."
    use AshEnterpriseWeb.DailyLive.Surface, ui: AshEnterpriseWeb.A2ui.ErasureUI
  end
end
