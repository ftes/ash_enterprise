defmodule AshEnterpriseWeb.A2uiLive do
  @moduledoc """
  The hand-written A2UI surfaces at `/app/:surface`, and the chrome every
  surface page shares.

  The thin surfaces (a renderer over a UI module and nothing else) are not
  here: `AshEnterpriseWeb.SurfaceLive` generates them from the registry. What
  is here adds live behaviour a UI module cannot declare, and each is declared
  `renderer: :specialist` in `AshEnterprise.Surfaces`: the two legacy-estate
  surfaces raise a banner when another application changes their rows, and
  golden records says when it is reading at an earlier instant.

  Each `use`s `AshA2ui.LiveRenderer`, which handles mount, render and the
  `a2ui:message` event. What we supply is the seam that matters: `actor_fn` and
  `tenant_fn`.

  Those two callbacks are what make the surface safe. `AshA2ui` resolves data by
  running the resource's own read actions with the actor we hand it, so every
  surface is filtered by the same policies as the admin UI and the API. The
  renderer does not need to know anything about authorization, and there is no
  way for it to bypass it — see `docs/manifesto/05-agents-are-users.md`.

  `AshEnterpriseWeb.Plugs.LoadActorContext` has already attached the resolved
  authorization context to `current_user`, so `actor_fn` is a plain assign read
  rather than a per-mount query, and `tenant_fn` reads the tenant back off that
  context. It does *not* read `current_user.organization_id`: `User` is
  `tenant?: false` and has no such attribute, so that access raises `KeyError` —
  which is what it did, on every surface, until the first time anyone signed in.
  """

  defmodule Chrome do
    @moduledoc """
    The application shell around a surface.

    `AshA2ui.LiveRenderer`'s default `render/1` returns the bare hook div, which
    is correct for a library — it has no idea what application it is inside —
    but it meant these pages rendered with no navbar, no container and content
    flush to the viewport edge, while the navbar elsewhere linked *to* them.

    The width is the reason this is a wrapper rather than a plain
    `<Layouts.app>` call: the default content column is `max-w-2xl`, sized for
    prose, and a data table inside it is unreadable.
    """

    use Phoenix.Component

    alias AshEnterpriseWeb.Layouts

    def page(assigns) do
      ~H"""
      <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
        {AshA2ui.LiveRenderer.surface_container(assigns)}
      </Layouts.app>
      """
    end
  end

  defmodule Cue do
    @moduledoc """
    The "somebody else changed this" banner, shared by the two live surfaces.

    Extracted when the second live surface arrived, because the interesting parts of it are
    non-obvious enough that two copies would drift:

      * The element is **keyed on the counter**, so it is genuinely removed and re-added on each
        refresh. `phx-mounted` fires on insertion, so without the key it animates once and then
        never again — which reads as the feature working for the first change and being broken
        for every one after it.
      * The counter is bumped on the renderer's debounced `{:ash_a2ui, :refresh}`, not on the
        broadcast. Announcing an update 150 ms before the table rebuilds looks like a bug even
        though nothing is wrong.
      * The timer is cancelled and replaced rather than accumulated, so a burst of changes
        leaves one banner with a count rather than a queue of overlapping fades.

    There is deliberately **no highlight on the changed row**, and that is a limitation rather
    than a choice — the A2UI renderer owns the DOM inside the surface and its components render
    into shadow DOM, which none of the three standard cue techniques can reach. The reasoning is
    written up under `## Visual cue` in docs/plans/ash-strangler-in-reference-app.md.
    """

    use Phoenix.Component

    alias Phoenix.LiveView.JS

    @visible_ms 6_000

    @doc "How long a banner stays up before it fades itself out."
    def visible_ms, do: @visible_ms

    @doc """
    Bumps the counter and restarts the fade timer. Returns the updated socket.

    Takes the socket rather than being a `handle_info` clause because the two surfaces have to
    call `AshA2ui.LiveRenderer.handle_notification/3` themselves — the refresh is the renderer's
    business and the banner is ours.
    """
    def bump(socket) do
      if socket.assigns[:cue_ref], do: Process.cancel_timer(socket.assigns.cue_ref)
      ref = Process.send_after(self(), :clear_cue, @visible_ms)

      Phoenix.Component.assign(socket,
        cue: (socket.assigns[:cue] || 0) + 1,
        cue_ref: ref
      )
    end

    @doc "Clears the banner."
    def clear(socket), do: Phoenix.Component.assign(socket, cue: nil, cue_ref: nil)

    attr :cue, :integer, default: nil, doc: "refresh counter; nil hides the banner"
    attr :id_prefix, :string, required: true, doc: "so two surfaces on one page cannot collide"
    attr :message, :string, required: true

    def banner(assigns) do
      ~H"""
      <div :if={@cue} id={"#{@id_prefix}-cue-#{@cue}"} class="mb-4">
        <div
          class="flex items-center gap-2.5 rounded-base border-2 border-border bg-yellow px-4 py-2 text-sm text-on-vivid shadow-shadow"
          phx-mounted={
            JS.transition(
              {"transition-all duration-500 ease-out", "opacity-0 -translate-y-1",
               "opacity-100 translate-y-0"},
              time: 500
            )
          }
        >
          <span class="relative flex size-2">
            <span class="absolute inline-flex size-2 animate-ping rounded-full bg-on-vivid opacity-60" />
            <span class="relative inline-flex size-2 rounded-full bg-on-vivid" />
          </span>
          <span>
            {@message}
            <span :if={@cue > 1} class="font-heading">({@cue} updates)</span>
          </span>
        </div>
      </div>
      """
    end
  end

  defmodule LegacyUsers do
    @moduledoc """
    A2UI surface for the legacy read model, and the only one here that is live.

    The `:pubsub` option is what separates this from the thin surfaces. They are
    built once on mount and stay as they were until you reload; this one
    subscribes, and rebuilds its data model when something changes the underlying
    rows -- including when the change was made by an application that has never
    heard of Ash.

    ## The chain, and why every link is declared rather than inferred

        legacy INSERT
          -> ledger AFTER trigger on legacy.users (`ledger? true` on the mapping): a durable
                                                  ledger row, then pg_notify 'wake:<id>'
          -> AshStrangler.Listener                (started in AshEnterprise.Application;
                                                   nudges the drain, builds no notification)
          -> AshEnterprise.Ledger.UserDrainWorker (claim, ingest, mark: one transaction)
          -> COMMIT
          -> AshEnterprise.Ledger.UserAnnouncer   (one notification per drained event, via
                                                   AshStrangler.Listener.notify/2)
          -> `pub_sub` block on AshEnterprise.Legacy.User
          -> "legacy_users:created" on AshEnterprise.PubSub
          -> here

    The announcer is the link that is easy to lose. A `ledger?` source never reaches the
    resource's notifiers on its own, so without it this surface would stop updating and
    nothing would say so.

    `AshA2ui.LiveRenderer` does not introspect topics -- it cannot know which
    publications a resource declares -- so they have to come from somewhere.
    Writing them out here would make them a second spelling of the `pub_sub`
    block, and a typo in either would produce a surface that silently never
    updates. `AshEnterprise.Surfaces.topics/1` reads them off the
    publications instead, so there is one declaration and the subscription is
    derived from it.

    The `use` options look like they must be compile-time literals and are not:
    the macro injects them into the body of `__ash_a2ui_config__/0`, so a
    function call there is evaluated per call.

    ## What a refresh actually does

    `AshA2ui.LiveRenderer` debounces 150 ms and then rebuilds the whole data
    model through `AshA2ui.Info.build_data_model/2` -- carrying the viewer's
    current search, sort and page, so a background change does not throw away
    what they were looking at. The rebuild runs under `actor_fn`, which means the
    rows a viewer ends up seeing are the rows their own policies allow, not the
    rows the listener could read. The notification says *something changed*; it
    never says *what you may see*.

    ## The visual cue, and where the boundary is

    A banner above the surface announces the change and fades itself out. It is
    LiveView's own DOM, so `phx-mounted` works there exactly as it does anywhere
    else -- the element is genuinely added to the page when `@cue` becomes
    non-nil, which is what `phx-mounted` fires on.

    There is deliberately **no highlight on the changed row**, and that is a real
    limitation rather than a decision. The A2UI renderer owns everything inside
    `#ash-a2ui-surface`: `phx-update="ignore"` tells LiveView to keep out, and
    the components render into shadow DOM. So none of the three standard cue
    techniques reach a row:

      * `push_event` + `liveSocket.execJS` needs the element in the light DOM and
        carrying a `data-*` command LiveView rendered. LiveView renders no rows
        here, and `document.querySelectorAll` does not pierce a shadow root.
      * `phx-mounted` needs LiveView to render the element. Same reason.
      * A CSS keyframe on insertion needs the rule inside the shadow root. App
        stylesheets do not cross the boundary; only inherited custom properties
        (`--a2ui-*`) do.

    What a row-level highlight would actually take is written up under
    `## Visual cue` in docs/plans/ash-strangler-in-reference-app.md.
    """
    use AshA2ui.LiveRenderer,
      action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
      locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
      gettext_backend: {AshEnterpriseWeb.Gettext, "ash_a2ui"},
      ui: AshEnterpriseWeb.A2ui.LegacyUserUI,
      deep_link: true,
      actor_fn: &__MODULE__.actor/1,
      tenant_fn: &__MODULE__.tenant/1,
      pubsub: [
        module: AshEnterprise.PubSub,
        topics: AshEnterprise.Surfaces.topics(AshEnterpriseWeb.A2ui.LegacyUserUI)
      ]

    alias AshEnterprise.Security.ActorContext
    alias AshEnterpriseWeb.A2uiLive.Cue
    alias AshEnterpriseWeb.Layouts

    def actor(socket), do: socket.assigns[:current_user]

    def tenant(socket), do: ActorContext.tenant(socket.assigns[:current_user])

    @impl true
    def mount(params, session, socket) do
      {:ok, socket} =
        AshA2ui.LiveRenderer.mount(__ash_a2ui_config__(), params, session, socket)

      {:ok, assign(socket, cue: nil, cue_ref: nil)}
    end

    # The renderer coalesces broadcasts into one debounced refresh and sends
    # itself `{:ash_a2ui, :refresh}` when the window closes. The cue is raised on
    # THAT rather than on the broadcast, so the banner and the rebuilt table
    # arrive together -- announcing an update 150 ms before it lands reads as a
    # bug even though nothing is wrong.
    #
    # Matching a message the renderer treats as internal is a real coupling, and
    # it is deliberately the degrading kind: if that tuple ever changes shape
    # this clause simply stops matching, the catch-all below still delegates, and
    # what is lost is the banner rather than the refresh.
    @impl true
    def handle_info({:ash_a2ui, :refresh} = message, socket) do
      {:noreply, socket} =
        AshA2ui.LiveRenderer.handle_notification(__ash_a2ui_config__(), message, socket)

      {:noreply, Cue.bump(socket)}
    end

    def handle_info(:clear_cue, socket) do
      {:noreply, Cue.clear(socket)}
    end

    def handle_info(message, socket) do
      AshA2ui.LiveRenderer.handle_notification(__ash_a2ui_config__(), message, socket)
    end

    @impl true
    def render(assigns) do
      ~H"""
      <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
        <Cue.banner
          cue={@cue}
          id_prefix="legacy"
          message="The legacy application changed these rows. The table below was rebuilt"
        />
        {AshA2ui.LiveRenderer.surface_container(assigns)}
      </Layouts.app>
      """
    end
  end

  defmodule ProjectedUsers do
    @moduledoc """
    A2UI surface over `projected_users` — the legacy estate, in a table this application owns.

    The second live surface, and the one that answers a question the first one cannot. On
    `/app/legacy-users` the rows are a view over `legacy.users`: modern shape, legacy storage,
    no writes, no audit trail. Here they are ordinary rows in an ordinary table, and the update
    that arrives when somebody writes legacy is a plain `Ash.Notifier.PubSub` broadcast from a
    plain Ash action.

    ## Nothing here is strangler-aware, and that is the whole claim

    Compare the `use` block with `LegacyUsers`'s: they are the same options over a different UI
    module. This one subscribes to `projected_users:*` because
    `AshEnterprise.Accounts.ProjectedUser` declares those publications, not because anything
    knows a legacy database exists. The write that triggers the broadcast came from
    `AshEnterprise.Ledger.UserIngestion`, run by the change ledger's drain, and this surface
    cannot tell it apart from a create made by a person in the admin UI — which is the property
    that makes the projection worth having.

    The consequence worth stating: on the legacy surface the notification has to be
    *synthesized*, because no Ash action ran and `Ash.Notifier` dereferences
    `notification.action.name` unconditionally. Here it is real. `publish :project, [...]` would
    work; `publish_all` is used only so one helper can read both surfaces' topics.

    ## The lag is on screen

    A projection is not synchronous with the legacy write — the wake is sent when the
    legacy transaction commits, the listener nudges the drain, the drain writes — so `projected_at` is a column rather than an
    implementation detail. Watching the two surfaces update a beat apart is the honest picture
    of what this design gives you, and hiding it would be claiming a guarantee it does not make.
    """
    use AshA2ui.LiveRenderer,
      action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
      locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
      gettext_backend: {AshEnterpriseWeb.Gettext, "ash_a2ui"},
      ui: AshEnterpriseWeb.A2ui.ProjectedUserUI,
      deep_link: true,
      actor_fn: &__MODULE__.actor/1,
      tenant_fn: &__MODULE__.tenant/1,
      pubsub: [
        module: AshEnterprise.PubSub,
        topics: AshEnterprise.Surfaces.topics(AshEnterpriseWeb.A2ui.ProjectedUserUI)
      ]

    alias AshEnterprise.Security.ActorContext
    alias AshEnterpriseWeb.A2uiLive.Cue
    alias AshEnterpriseWeb.Layouts

    def actor(socket), do: socket.assigns[:current_user]

    def tenant(socket), do: ActorContext.tenant(socket.assigns[:current_user])

    @impl true
    def mount(params, session, socket) do
      {:ok, socket} =
        AshA2ui.LiveRenderer.mount(__ash_a2ui_config__(), params, session, socket)

      {:ok, assign(socket, cue: nil, cue_ref: nil)}
    end

    # See `Cue` for why the counter is bumped here, on the renderer's debounced refresh, rather
    # than on the broadcast.
    @impl true
    def handle_info({:ash_a2ui, :refresh} = message, socket) do
      {:noreply, socket} =
        AshA2ui.LiveRenderer.handle_notification(__ash_a2ui_config__(), message, socket)

      {:noreply, Cue.bump(socket)}
    end

    def handle_info(:clear_cue, socket) do
      {:noreply, Cue.clear(socket)}
    end

    def handle_info(message, socket) do
      AshA2ui.LiveRenderer.handle_notification(__ash_a2ui_config__(), message, socket)
    end

    @impl true
    def render(assigns) do
      ~H"""
      <Layouts.app flash={@flash} page={assigns[:page]} width="max-w-7xl">
        <Cue.banner
          cue={@cue}
          id_prefix="projected"
          message="A legacy write was projected into this application's own table"
        />
        {AshA2ui.LiveRenderer.surface_container(assigns)}
      </Layouts.app>
      """
    end
  end

  defmodule MdmGolden do
    @moduledoc """
    A2UI surface for the golden records (MDM-6).

    `?as_of=` reads it at an instant (PROD-47, `time_travel: true`): the
    source identities table shows who each identity pointed at then, and
    the surface is view-only. The people themselves are not temporal, so
    their names and merged flags are today's. The time-travel page links
    here at the instant its scrubber is on.
    """
    use AshA2ui.LiveRenderer,
      action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
      locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
      gettext_backend: {AshEnterpriseWeb.Gettext, "ash_a2ui"},
      ui: AshEnterpriseWeb.A2ui.MdmGoldenUI,
      deep_link: true,
      time_travel: true,
      actor_fn: &__MODULE__.actor/1,
      tenant_fn: &__MODULE__.tenant/1

    import AshEnterpriseWeb.StatusComponents, only: [status_message: 1]

    alias AshEnterprise.Platform.LocalTime
    alias AshEnterprise.Security.ActorContext
    alias AshEnterpriseWeb.A2uiLive.Chrome
    alias AshEnterpriseWeb.Layouts

    def actor(socket), do: socket.assigns[:current_user]

    def tenant(socket), do: ActorContext.tenant(socket.assigns[:current_user])

    def render(%{ash_a2ui_as_of: %DateTime{}} = assigns) do
      ~H"""
      <Layouts.app
        flash={@flash}
        page={assigns[:page]}
        as_of={@ash_a2ui_as_of}
        width="max-w-7xl"
      >
        <.status_message id="golden-as-of" kind={:warning}>
          <div class="flex flex-wrap items-center justify-between gap-3">
            <span>
              Source identities as of {LocalTime.stamp(@ash_a2ui_as_of)}. The people are shown as
              they are today. Nothing here can be changed.
            </span>
            <.link navigate={now_path(@ash_a2ui_uri)} class="font-heading underline">
              Return to now
            </.link>
          </div>
        </.status_message>
        {AshA2ui.LiveRenderer.surface_container(assigns)}
      </Layouts.app>
      """
    end

    def render(assigns), do: Chrome.page(assigns)

    defp now_path(uri) when is_binary(uri) do
      %URI{path: path, query: query} = URI.parse(uri)
      AshA2ui.AsOf.put_param(if(query, do: "#{path}?#{query}", else: path), nil)
    end

    defp now_path(_no_uri), do: "/app/mdm/golden"
  end
end
