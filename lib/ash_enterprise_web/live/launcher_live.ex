defmodule AshEnterpriseWeb.LauncherLive do
  @moduledoc """
  The launcher at `/app`: the front door, where sign-in lands.

  A grid of the key interfaces, rendered from the surface registry
  (`AshEnterprise.Surfaces`): my day first, then each layer of the application
  from the records up (`AshEnterprise.Surfaces.Layers`), with only the
  surfaces the viewer may open (`Surfaces.openable/1`: an open door, over a
  resource they may read). Nothing on this page names a surface by hand, so
  a surface added to the registry appears here (and in the nav, and over ACP)
  without anybody remembering to link it.

  It is the full-page form of the ctrl+k launcher (`AshEnterpriseWeb.Shell`):
  the same surfaces, and the filter box narrows them the way the launcher's
  input does (`AshA2ui.Shell.filter_surfaces/2`). Enter opens the first one
  left.

  Today leads, full width, with its live summary: the day's pulse
  (`AshEnterprise.Agents.Today.pulse/1`) and the morning brief's status. The
  same pulse puts a short signal on the cards it speaks for — approvals
  waiting, the next event, conversation counts, linked accounts. Every number
  is an ordinary read as the viewer, run off the LiveView process once the
  socket connects (the dead render shows the grid without them), and re-read
  when a brief or a task changes.

  ## How do I…

  A card whose surface a proven journey walks carries a "How do I…" line under
  it: a link to each guide the viewer may read whose journey opens, lands on or
  acts on that surface, and that an approved run proves now
  (`AshEnterprise.Guides.by_surface/2`, one read as the viewer, off the LiveView
  process once the socket connects, like the signals). A stale guide is on no
  card. The line sits under the card, not in it, because the card is
  itself a link.

  Under those groups, the viewer's own pinned apps ("My apps"):
  surfaces they composed in the agent chat and pinned
  (`AshEnterprise.Assistant.PinnedApp`, owner-only), read as them once the
  socket connects. Nobody else's launcher lists them.

  ## Views by audience

  `?for=reviewer` (or `builder`, `operator`, `member`) narrows the grid to
  the surfaces declared for that audience (`Surfaces.for_audience/2`), so a
  reviewer, a builder and an operator each see their own launcher. It only
  narrows: the doors and policies still decide what is listed at all, and an
  unknown name shows everything. The Builders view is empty for a person
  without the builder capability (`ActorContext.builder?/1`); the audience tag
  says who a surface is for, the grant says who may build.

  ## Finding a record

  When nothing on the grid matches what was typed, Enter looks the text up as
  a business reference or a run id (`AshEnterprise.Surfaces.Search`, as the
  viewer). One record found opens on its surface, through the deep link that
  re-authorizes it; several are listed. A surface that could not be searched
  is named, so a failed lookup never reads as "nothing found".

  Replaces the operator hub (`/app/hub`, and `/app/demo` before it), which
  both redirect here.
  """

  use AshEnterpriseWeb, :live_view

  alias AshEnterprise.Agents.{MorningBrief, Today}
  alias AshEnterprise.Assistant.PinnedApp
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Guides
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.{Layers, Search}
  alias AshEnterpriseWeb.Layouts
  alias AshEnterpriseWeb.Shell

  # Which pulse line speaks for which card.
  @signal_cards %{
    "Approvals" => :approvals,
    "Action items" => :action_items,
    "Next up" => :calendar,
    "Inbox" => :inbox,
    "Slack" => :slack
  }

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns[:current_user]
    groups = actor |> Surfaces.openable() |> Layers.group()

    socket =
      assign(socket,
        page_title: gettext("Key interfaces"),
        product_name: AshEnterprise.Brand.product_name(),
        email: actor && to_string(actor.email),
        all_groups: groups,
        audience: nil,
        found: nil,
        pulse: nil,
        brief: nil,
        signals: %{},
        pins: [],
        entries: Shell.surfaces(actor),
        guides: %{},
        loading: MapSet.new(),
        filter: to_form(%{"q" => ""}, as: :launch),
        shown: nil,
        dev_routes?: Application.get_env(:ash_enterprise, :dev_routes, false)
      )

    if connected?(socket) do
      for resource <- [MorningBrief, HumanTask, Task],
          topic <- Surfaces.topics(resource, ActorContext.tenant(actor)) do
        Phoenix.PubSub.subscribe(AshEnterprise.PubSub, topic)
      end

      {:ok, socket |> load_signals() |> load_pins() |> load_guides()}
    else
      {:ok, socket}
    end
  end

  # The audience view. Narrowing only: the groups were read through the doors
  # and policies on mount. The Builders view has one more condition, because
  # belonging to an audience is not the capability: without the builder grant
  # (`ActorContext.builder?/1`) it is empty, not a list of other people's
  # builder apps.
  @impl true
  def handle_params(params, _uri, socket) do
    audience = Surfaces.audience(params["for"])

    groups =
      socket.assigns.all_groups
      |> Enum.map(&%{&1 | surfaces: Surfaces.for_audience(&1.surfaces, audience)})
      |> Enum.reject(&(&1.surfaces == []))
      |> builder_view(audience, socket.assigns[:current_user])

    {:noreply,
     assign(socket,
       audience: audience,
       today: Enum.find_value(groups, &Enum.find(&1.surfaces, fn s -> s.key == :today end)),
       groups:
         groups
         |> Enum.map(&%{&1 | surfaces: Enum.reject(&1.surfaces, fn s -> s.key == :today end)})
         |> Enum.reject(&(&1.surfaces == []))
     )}
  end

  defp builder_view(groups, :builder, actor) do
    if ActorContext.builder?(actor), do: groups, else: []
  end

  defp builder_view(groups, _audience, _actor), do: groups

  # A brief or a task changed: re-read the summary. Whatever arrives on those
  # topics (a Notification, a Broadcast, a bare map) means the same thing.
  @impl true
  def handle_info(_notification, socket), do: {:noreply, load_signals(socket)}

  # Until every read started on connect has answered, the page says it is busy
  # (`aria-busy`): what it shows is not yet what it will show.
  @impl true
  def handle_async(name, result, socket),
    do: {:noreply, socket |> update(:loading, &MapSet.delete(&1, name)) |> loaded(name, result)}

  defp loaded(socket, :signals, {:ok, {pulse, brief}}) do
    signals =
      Enum.reduce(pulse, %{}, fn row, acc ->
        case signal_card(row.signal) do
          nil -> acc
          :accounts -> Map.update(acc, :accounts, 1, &(&1 + 1))
          key -> Map.put(acc, key, row.value)
        end
      end)
      |> Map.update(:accounts, nil, &ngettext("%{count} linked", "%{count} linked", &1))

    assign(socket, pulse: pulse, brief: brief, signals: signals)
  end

  # A summary that could not be read is a quieter card, not a broken page.
  defp loaded(socket, :signals, {:exit, _reason}), do: socket

  defp loaded(socket, :pins, {:ok, {:ok, pins}}), do: assign(socket, :pins, pins)
  defp loaded(socket, :pins, _failed), do: socket

  defp loaded(socket, :guides, {:ok, guides}), do: assign(socket, :guides, guides)
  defp loaded(socket, :guides, {:exit, _reason}), do: socket

  # Narrow the grid as the launcher's input narrows its list. `shown` is the
  # matching surface keys, or nil for all of them.
  @impl true
  def handle_event("filter", %{"launch" => %{"q" => q}}, socket) do
    {:noreply,
     assign(socket,
       filter: to_form(%{"q" => q}, as: :launch),
       shown: shown(socket, q),
       found: nil
     )}
  end

  # Enter: the first app left, else the record the text names, read as the
  # viewer. The deep link re-authorizes whatever is opened.
  def handle_event("launch", %{"launch" => %{"q" => q}}, socket) do
    case matches(socket, q) do
      [%{"id" => id} | _] ->
        {:noreply, push_navigate(socket, to: Surfaces.fetch!(id).path)}

      [] ->
        case Search.find(q, socket.assigns[:current_user]) do
          %{hits: [hit], failed: []} ->
            {:noreply, redirect(socket, to: hit.path)}

          found ->
            {:noreply,
             assign(socket,
               filter: to_form(%{"q" => q}, as: :launch),
               shown: MapSet.new(),
               found: found
             )}
        end
    end
  end

  defp matches(socket, q), do: AshA2ui.Shell.filter_surfaces(socket.assigns.entries, q)

  defp shown(socket, q) do
    if String.trim(q) == "",
      do: nil,
      else: socket |> matches(q) |> MapSet.new(&String.to_existing_atom(&1["id"]))
  end

  # Whether the results region has anything to say: records Enter looked up,
  # or a filter that left nothing on the grid. Empty, it takes no space.
  defp results?(found, shown), do: found != nil or (shown != nil and MapSet.size(shown) == 0)

  defp shown?(_surface, nil), do: true
  defp shown?(surface, shown), do: MapSet.member?(shown, surface.key)

  defp load_pins(socket) do
    actor = socket.assigns[:current_user]
    opts = [actor: actor, tenant: ActorContext.tenant(actor), authorize?: true]

    socket
    |> loading(:pins)
    |> start_async(:pins, fn -> PinnedApp.mine(opts) end)
  end

  # The guides verify the lock and the approved runs on every read, so they are
  # read off the LiveView process once the socket connects, in the locale the page
  # is drawn in (a spawned task does not inherit it).
  defp load_guides(socket) do
    actor = socket.assigns[:current_user]
    locale = Gettext.get_locale(AshEnterpriseWeb.Gettext)

    socket
    |> loading(:guides)
    |> start_async(:guides, fn -> Guides.by_surface(locale, actor) end)
  end

  defp load_signals(socket) do
    actor = socket.assigns[:current_user]
    opts = [actor: actor, tenant: ActorContext.tenant(actor)]

    socket
    |> loading(:signals)
    |> start_async(:signals, fn ->
      {:ok, pulse} = Today.pulse(opts)

      brief =
        case Today.latest_brief(opts) do
          {:ok, %MorningBrief{} = brief} -> brief
          _none -> nil
        end

      {pulse, brief}
    end)
  end

  defp loading(socket, name), do: update(socket, :loading, &MapSet.put(&1, name))

  defp signal_card(signal) do
    cond do
      Map.has_key?(@signal_cards, signal) -> @signal_cards[signal]
      String.ends_with?(signal, " sync") -> :accounts
      true -> nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
      <div id="launcher" class="space-y-10" aria-busy={MapSet.size(@loading) > 0 && "true"}>
        <header class="space-y-1">
          <h1 class="font-display text-3xl tracking-tight">{gettext("Key interfaces")}</h1>
          <p class="max-w-3xl text-sm text-foreground/70">
            <span :if={!@email}>
              {gettext("Everything you run in %{product}, one link away.", product: @product_name)}
            </span>
            <span :if={@email}>
              {gettext("Everything you run in %{product}, one link away — signed in as %{email}.",
                product: @product_name,
                email: @email
              )}
            </span>
          </p>
          <.form
            for={@filter}
            id="launch-filter"
            phx-change="filter"
            phx-submit="launch"
            class="max-w-md pt-3"
          >
            <.input
              field={@filter[:q]}
              type="search"
              label={gettext("Filter your apps")}
              placeholder={gettext("Calendar, lineage, time travel…")}
              autocomplete="off"
              phx-debounce="100"
            />
          </.form>
          <p class="text-xs text-foreground/60">
            {gettext(
              "From any page, ctrl k opens this list and ctrl p runs a command or asks the agent."
            )}
            {gettext(
              "Enter on a licence number, a person's email or a run id opens that record, here and in ctrl k."
            )}
          </p>
          <nav id="launch-audience" aria-label={gettext("Show the apps for")} class="pt-2">
            <ul class="flex flex-wrap gap-2">
              <li>
                <.link
                  id="launch-for-all"
                  patch={~p"/app"}
                  aria-current={if(is_nil(@audience), do: "page")}
                  class={audience_class(is_nil(@audience))}
                >
                  {gettext("Everyone")}
                </.link>
              </li>
              <li :for={{key, label} <- Surfaces.audiences()}>
                <.link
                  id={"launch-for-#{key}"}
                  patch={~p"/app?#{[for: key]}"}
                  aria-current={if(@audience == key, do: "page")}
                  class={audience_class(@audience == key)}
                >
                  {Surfaces.translate(label)}
                </.link>
              </li>
            </ul>
          </nav>
        </header>

        <%!-- What Enter or the filter found, announced without moving focus
              from the input: the region stays on the page between searches. --%>
        <.live_region
          id="launch-results"
          class={["space-y-3", !results?(@found, @shown) && "sr-only"]}
        >
          <section :if={@found} id="launch-found" class="space-y-3">
            <h2 class="font-heading text-lg">{gettext("Records")}</h2>
            <ul :if={@found.hits != []} class="space-y-2">
              <li :for={hit <- @found.hits}>
                <.link
                  id={"launch-hit-#{hit.surface.key}-#{hit.id}"}
                  href={hit.path}
                  class="font-heading underline"
                >
                  {Surfaces.translate(hit.surface.label)}
                </.link>
                <span class="text-sm text-foreground/70">
                  {gettext("matched on %{field}", field: Labels.field(hit.field, @locale))}
                </span>
              </li>
            </ul>
          </section>

          <.empty_state
            :if={@shown && MapSet.size(@shown) == 0 && (is_nil(@found) || @found.hits == [])}
            icon="hero-magnifying-glass"
          >
            <span id="launch-no-match">
              {gettext("No app or record matches “%{query}”.", query: @filter[:q].value)}
            </span>
          </.empty_state>
        </.live_region>

        <.status_message
          id="launch-search-failed"
          role="alert"
          show={@found != nil and @found.failed != []}
          kind={:error}
        >
          {gettext("Could not search %{surfaces}. Try again, or open it and search there.",
            surfaces: Enum.map_join(@found.failed, ", ", &Surfaces.translate(&1.label))
          )}
        </.status_message>

        <%!-- The lead: Today, with the day's pulse. Full width and in the
              primary tone, because the day is why you opened the app. --%>
        <.link
          :if={@today && shown?(@today, @shown)}
          id="launch-today"
          navigate={@today.path}
          class="group block rounded-base focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background"
        >
          <.card accent="main" class="transition-transform group-hover:-translate-y-0.5">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <h2 class="flex items-center gap-3 text-xl font-heading">
                <span class="grid size-10 shrink-0 place-items-center rounded-base border-2 border-border bg-main text-on-vivid">
                  <.icon name={@today.icon} class="size-5" />
                </span>
                {Surfaces.translate(@today.label)}
              </h2>
              <.badge :if={@brief} id="launch-brief" status={@brief.status} sticker>
                {gettext("Morning brief")} · {Today.brief_status(@brief.status)}
              </.badge>
              <.badge :if={@pulse && !@brief} id="launch-brief" tone="yellow" sticker>
                {gettext("No morning brief yet")}
              </.badge>
            </div>
            <p class="max-w-3xl text-sm text-foreground/75">{Surfaces.translate(@today.blurb)}</p>
            <dl
              :if={@pulse}
              id="launch-pulse"
              class="grid gap-x-6 gap-y-1.5 pt-1 text-sm sm:grid-cols-2 lg:grid-cols-3"
            >
              <div :for={row <- @pulse} class="flex min-w-0 gap-2">
                <dt class="shrink-0 font-heading">{row.signal}</dt>
                <dd class="truncate text-foreground/75">{row.value}</dd>
              </div>
            </dl>
            <p :if={!@pulse} class="text-sm text-foreground/60">{gettext("Reading your day…")}</p>
          </.card>
        </.link>

        <section
          :for={group <- @groups}
          :if={Enum.any?(group.surfaces, &shown?(&1, @shown))}
          id={"launch-group-#{group.key}"}
          class="space-y-3"
        >
          <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
            <h2 class="font-heading text-lg">{Surfaces.translate(group.label)}</h2>
            <p class="text-sm text-foreground/60">{Surfaces.translate(group.blurb)}</p>
          </div>
          <ul class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            <li
              :for={surface <- group.surfaces}
              :if={shown?(surface, @shown)}
              class="flex min-w-0 flex-col gap-2"
            >
              <.link
                id={"launch-#{surface.key}"}
                navigate={surface.path}
                class="group block flex-1 rounded-base focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background"
              >
                <.card
                  accent={accent(group.key)}
                  class="h-full transition-transform group-hover:-translate-y-0.5"
                >
                  <div class="flex flex-wrap items-start justify-between gap-3">
                    <h3 class="flex items-center gap-2.5 font-heading">
                      <span class="grid size-8 shrink-0 place-items-center rounded-base border-2 border-border bg-background">
                        <.icon name={surface.icon} class="size-4" />
                      </span>
                      {Surfaces.translate(surface.label)}
                    </h3>
                    <.badge :if={@signals[surface.key]} id={"launch-#{surface.key}-signal"}>
                      {@signals[surface.key]}
                    </.badge>
                  </div>
                  <p class="text-sm text-foreground/75">{Surfaces.translate(surface.blurb)}</p>
                </.card>
              </.link>
              <p
                :if={@guides[Atom.to_string(surface.key)]}
                id={"launch-#{surface.key}-how"}
                class="flex flex-wrap items-baseline gap-x-2 gap-y-1 px-1 text-sm"
              >
                <span class="font-heading text-foreground/70">{gettext("How do I…")}</span>
                <.link
                  :for={guide <- @guides[Atom.to_string(surface.key)]}
                  id={"launch-#{surface.key}-how-#{guide.surface.key}"}
                  navigate={guide.surface.path}
                  class="underline decoration-2 underline-offset-2 hover:text-main"
                >
                  {guide.title}
                </.link>
              </p>
            </li>
          </ul>
        </section>

        <section :if={@pins != []} id="launch-group-mine" class="space-y-3">
          <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
            <h2 class="font-heading text-lg">{gettext("My apps")}</h2>
            <p class="text-sm text-foreground/60">
              {gettext("Views you composed in the agent chat and pinned. Only you see them.")}
            </p>
          </div>
          <ul class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            <li :for={pin <- @pins}>
              <.link
                id={"launch-mine-#{pin.id}"}
                navigate={~p"/app/mine/#{pin.id}"}
                class="group block h-full rounded-base focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background"
              >
                <.card accent="main" class="h-full transition-transform group-hover:-translate-y-0.5">
                  <h3 class="flex items-center gap-2.5 font-heading">
                    <span class="grid size-8 shrink-0 place-items-center rounded-base border-2 border-border bg-background">
                      <.icon name={pin_icon(pin.display)} class="size-4" />
                    </span>
                    {pin.title}
                  </h3>
                  <p class="text-sm text-foreground/75">{gettext("Pinned from the agent chat.")}</p>
                </.card>
              </.link>
            </li>
          </ul>
        </section>

        <.empty_state :if={!@today and @groups == []} icon="hero-lock-closed">
          {gettext("Nothing is open to you yet. An administrator grants access by role.")}
        </.empty_state>

        <%!-- Not registry surfaces: the conversational consoles, and (only where
              its routes exist) the developer console. Plain hrefs for the dev
              routes, which a verified `~p` would warn about in test and prod. --%>
        <section id="launch-more" class="space-y-3 border-t-2 border-border pt-6">
          <h2 class="font-heading text-lg">{gettext("Helpers")}</h2>
          <div class="flex flex-wrap items-center gap-2.5">
            <.button navigate={~p"/agent"} variant="primary" size="sm">{gettext("Helper")}</.button>
            <.button navigate={~p"/legacy/agent"} size="sm">{gettext("Legacy helper")}</.button>
            <%= if @dev_routes? do %>
              <span class="ms-2 text-xs font-heading uppercase tracking-wide text-foreground/60">
                {gettext("Console")}
              </span>
              <.button href="/admin" variant="ghost" size="xs">{gettext("Admin")}</.button>
              <.button
                href="/clarity/architect/application:ash-enterprise/ash-diagram-clarity-content-er-diagram"
                variant="ghost"
                size="xs"
              >
                {gettext("Domain diagram")}
              </.button>
              <.button href="/canvas" variant="ghost" size="xs">{gettext("Canvas")}</.button>
              <.button href="/dev/dashboard" variant="ghost" size="xs">{gettext("Live dashboard")}</.button>
            <% end %>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp audience_class(current?) do
    [
      "inline-block rounded-base border-2 border-border px-3 py-1 text-sm font-heading focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-ring",
      if(current?,
        do: "bg-main text-on-vivid shadow-shadow",
        else: "bg-background hover:bg-secondary-background"
      )
    ]
  end

  defp pin_icon(:calendar), do: "hero-calendar-days"
  defp pin_icon(:board), do: "hero-view-columns"
  defp pin_icon(_table), do: "hero-table-cells"

  # One accent per group, so a group reads as a group across the grid.
  defp accent(:day), do: "main"
  defp accent(:canonical), do: "cyan"
  defp accent(:knowledge), do: "violet"
  defp accent(:decision), do: "red"
  defp accent(:process), do: "orange"
  defp accent(:agency), do: "pink"
  defp accent(:platform), do: "green"
  defp accent(_group), do: nil
end
