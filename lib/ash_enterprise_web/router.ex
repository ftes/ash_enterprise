defmodule AshEnterpriseWeb.Router do
  use AshEnterpriseWeb, :router

  use AshAuthentication.Phoenix.Router

  import AshAuthentication.Plug.Helpers

  # `POST /webhooks/:provider` is not here, and `mix phx.routes` does not list it: it is
  # mounted in the endpoint, ahead of `Plug.Parsers`, so a signature can cover the raw
  # bytes. See `AshEnterpriseWeb.Plugs.ProviderWebhooks` (ADR 0063).

  # Response headers for the JSON APIs (`:graphql`, `:api` and `:mcp`). A JSON body
  # is never a page, so its policy allows nothing to load, nothing to frame it
  # and no <base>; `nosniff` stops a browser reading it as anything but JSON.
  # No session is touched: the pipelines are bearer only. Phoenix 1.8 no
  # longer sends `x-frame-options`, so it is set here for clients that ignore
  # `frame-ancestors`.
  @api_headers %{
    "content-security-policy" => "default-src 'none'; frame-ancestors 'none'; base-uri 'none'",
    "x-frame-options" => "DENY"
  }

  defp put_api_headers(conn, _opts), do: put_secure_browser_headers(conn, @api_headers)

  # Mirrors :api. Without these the endpoint has no way to authenticate anybody:
  # every request arrives with a nil actor, the policy union grants nothing, and
  # the API answers `{"count": 0, "results": []}` to every query -- a successful
  # response containing nothing, which reads as "no data" rather than as "not
  # authenticated". Bearer only, deliberately: session auth here would make every
  # mutation reachable cross-origin.
  #
  # `AshGraphql.Plug` must run last; it reads the actor these plugs installed.
  pipeline :graphql do
    # What an error that ends the request is answered in, whatever the client accepts.
    plug :put_format, "json"
    plug :put_api_headers
    plug AshEnterpriseWeb.Plugs.ApiDeprecation
    plug AshEnterpriseWeb.Plugs.LoadFromBearer
    plug :set_actor, :user
    plug AshEnterpriseWeb.Plugs.LoadActorContext
    plug AshEnterpriseWeb.Plugs.PutLocale
    plug AshGraphql.Plug
  end

  # Content-Security-Policy for every HTML route.
  #
  # Three directives here are doing real work and cost nothing: `frame-ancestors
  # 'none'` blocks clickjacking, `object-src 'none'` kills the plugin surface, and
  # `base-uri 'self'` stops an injected <base> from re-pointing every relative URL.
  #
  # Two are weaker than they should be, and it is worth saying why rather than
  # letting a reader assume this is a considered maximum:
  #
  #   * `script-src` allows 'unsafe-inline' and 'unsafe-eval'. Clarity inlines
  #     its whole bundle and needs both, and the root layout's theme script is
  #     inline. Clarity is mounted only under `dev_routes`, so a release does not
  #     serve it; tightening this to `'self'` plus a per-request nonce for the
  #     theme script is still to do. LiveView itself needs neither. The two API
  #     explorers (GraphiQL, Swagger UI) do not come through this pipeline: they
  #     are mounted only under `dev_routes`, with their own headers
  #     (`:api_explorer`).
  #   * `style-src` allows 'unsafe-inline' because A2UI's components render into
  #     shadow DOM with their styles inlined, and because Phoenix's own error
  #     pages do the same.
  #
  # `connect-src` includes ws:/wss: because that is the LiveView socket.
  #
  # One thing that will confuse anyone comparing environments: **the header you
  # see in dev is not this string.** Tidewave rewrites it -- it adds
  # `https://tidewave.ai` to `script-src` and removes `frame-ancestors` outright,
  # because it needs to be framed. Tidewave is `only: [:dev]`, so production
  # serves exactly what is written here.
  @csp [
         "default-src 'self'",
         "img-src 'self' data: blob:",
         "font-src 'self' data:",
         "style-src 'self' 'unsafe-inline'",
         "script-src 'self' 'unsafe-inline' 'unsafe-eval'",
         "connect-src 'self' ws: wss:",
         "frame-ancestors 'none'",
         "base-uri 'self'",
         "object-src 'none'"
       ]
       |> Enum.join("; ")

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AshEnterpriseWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => @csp}
    # Keeps the session's token, which :load_from_session drops when it no longer signs
    # anyone in, for the refusal recorded below.
    plug AshEnterpriseWeb.Plugs.RecordEndedSession, :take
    plug :load_from_session
    # Must run after :load_from_session -- it resolves the authorization context
    # for whatever user that installed. See the plug's moduledoc.
    plug AshEnterpriseWeb.Plugs.LoadActorContext
    # After the actor context, which starts the request's correlation id: records a
    # session :load_from_session no longer signs in (an ended or deactivated one).
    plug AshEnterpriseWeb.Plugs.RecordEndedSession, :record
    # After the actor context: the organization's default locale is read
    # through the tenant it resolved (ADR 0060). Stored in the session for the
    # LiveView mount, which runs AshEnterpriseWeb.LiveLocale.
    plug AshEnterpriseWeb.Plugs.PutLocale, session: true
    # Last, for its page is drawn in the locale, with the session and the actor: an address
    # that names a world (`?world=`) the route cannot show gets a page that says so, with no
    # records. A live navigation makes no request, so each live session below that runs
    # `SurfaceDoor` has the same module as a hook.
    plug AshA2ui.World.Plug, html: {AshEnterpriseWeb.WorldAddress, :refused}
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug :put_api_headers
    plug AshEnterpriseWeb.Plugs.ApiDeprecation
    plug AshEnterpriseWeb.Plugs.LoadFromBearer
    plug :set_actor, :user
    plug AshEnterpriseWeb.Plugs.LoadActorContext
    plug AshEnterpriseWeb.Plugs.PutLocale
  end

  # Mirrors :api for the CSV export (`AshEnterpriseWeb.ExportController`), which
  # answers `text/csv` rather than JSON. Its refusals are still JSON, and a request
  # with no actor is refused at the door (401) rather than answered with an empty
  # file, as on :mcp.
  pipeline :api_csv do
    plug :accepts, ["csv"]
    plug :put_api_headers
    plug AshEnterpriseWeb.Plugs.LoadFromBearer
    plug :set_actor, :user
    plug AshEnterpriseWeb.Plugs.LoadActorContext
    plug AshEnterpriseWeb.Plugs.PutLocale
    plug AshEnterpriseWeb.Plugs.RequireActor
  end

  # Mirrors :api_csv for the operated journey runner (`AshEnterpriseWeb.OperatedRunController`),
  # which answers JSON: a request with no actor is refused at the door (401).
  pipeline :api_operated do
    plug :accepts, ["json"]
    plug :put_api_headers
    plug AshEnterpriseWeb.Plugs.LoadFromBearer
    plug :set_actor, :user
    plug AshEnterpriseWeb.Plugs.LoadActorContext
    plug AshEnterpriseWeb.Plugs.PutLocale
    plug AshEnterpriseWeb.Plugs.RequireActor
  end

  # The interactive explorers, GraphiQL at `/gql/playground` and Swagger UI at
  # `/api/json/swaggerui`, are mounted only under `dev_routes`: a release does
  # not serve them. Each sits ahead of its scope's catch-all `forward "/"`,
  # which would otherwise take the path. They serve HTML that loads scripts, so
  # they swap the JSON policy (`@api_headers`) for one that only stops framing
  # and an injected <base>. The OpenAPI document itself (`/api/json/open_api`) is
  # part of the API and stays mounted everywhere.
  if Application.compile_env(:ash_enterprise, :dev_routes) do
    pipeline :api_explorer do
      plug :put_secure_browser_headers, %{
        "content-security-policy" => "base-uri 'self'; frame-ancestors 'none'"
      }
    end
  end

  scope "/gql" do
    pipe_through [:graphql]

    if Application.compile_env(:ash_enterprise, :dev_routes) do
      scope "/" do
        pipe_through [:api_explorer]

        forward "/playground", Absinthe.Plug.GraphiQL,
          schema: Module.concat(["AshEnterpriseWeb.GraphqlSchema"]),
          interface: :simple
      end
    end

    forward "/", Absinthe.Plug, schema: Module.concat(["AshEnterpriseWeb.GraphqlSchema"])
  end

  scope "/api/json" do
    pipe_through [:api]

    if Application.compile_env(:ash_enterprise, :dev_routes) do
      scope "/" do
        pipe_through [:api_explorer]

        forward "/swaggerui", OpenApiSpex.Plug.SwaggerUI,
          path: "/api/json/open_api",
          default_model_expand_depth: 4
      end
    end

    forward "/", AshEnterpriseWeb.AshJsonApiRouter
  end

  # Bulk export out: one exportable resource as CSV, as the key's owner, behind the
  # export privilege (docs/runbooks/exports.md).
  scope "/api/exports", AshEnterpriseWeb do
    pipe_through [:api_csv]

    get "/:type", ExportController, :show
  end

  # Operated journey runs: begun and finished by the runner, as the operated tenant's
  # administrator persona, and proven here (docs/runbooks/operated-journey-runs.md).
  scope "/api/journeys/operated", AshEnterpriseWeb do
    pipe_through [:api_operated]

    post "/runs", OperatedRunController, :create
    post "/runs/:id/finish", OperatedRunController, :finish
  end

  scope "/", AshEnterpriseWeb do
    pipe_through :browser

    # --- The launcher --------------------------------------------------------
    #
    # The front door: every surface in the registry (AshEnterprise.Surfaces),
    # grouped, with Today leading. Sign-in lands here, and the root path, the
    # old operator hub (/app/hub) and its older address (/app/demo) redirect
    # here. A signed-out visitor is bounced to /sign-in by the on_mount.
    #
    # Every surface live_session below runs `SurfaceDoor` after the sign-in
    # check: it finds the registry entry for the LiveView, checks its door
    # (the same predicate ACP checks), and assigns the grouped nav.
    ash_authentication_live_session :launcher,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app", LauncherLive
    end

    get "/app/hub", PageController, :launcher
    get "/app/demo", PageController, :launcher

    # The nth row of a surface's list, as `/open <surface> <n>` asks for it.
    get "/app/r/:surface/row/:n", RecordController, :row

    # The deep link every reference link carries. With `ont_record_page` on for the person
    # it is the record's page; for everybody else the plug answers with what it has always
    # been: the record on its registry surface, re-authorized as the signed-in person, then
    # a redirect to the surface with the record selected. See AshEnterpriseWeb.RecordController.
    scope "/" do
      pipe_through AshEnterpriseWeb.Plugs.RecordPage

      ash_authentication_live_session :record,
        on_mount: [
          {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
          AshEnterpriseWeb.LiveLocale,
          AshA2ui.World.Plug,
          AshEnterpriseWeb.SurfaceDoor
        ] do
        live "/app/r/:surface/:id", RecordLive
      end
    end

    # The original bytes of a document a signature request names, to the people it names
    # (ADR 0074). 404 for anyone else. See AshEnterpriseWeb.AcknowledgementDocumentController.
    get "/app/acknowledgements/documents/:id", AcknowledgementDocumentController, :show

    # A guide's figures, by the digest the journey lock records. See
    # AshEnterpriseWeb.GuideFigureController.
    get "/app/guide/figures/:file", GuideFigureController, :show

    # A figure a release-certification review item cites, to a person who can read the
    # item. See AshEnterpriseWeb.CertificationFigureController.
    get "/app/certification/figures/:item_id/:sha256", CertificationFigureController, :show

    # --- A2UI surfaces -------------------------------------------------------
    #
    # Declarative, agent-renderable screens derived from resource metadata. Each
    # runs the resource's own read actions with the signed-in actor, so it is
    # filtered by the same policies as /admin and the APIs. Each entry's door
    # (the compliance surfaces' `:compliance`, say) is checked per page by
    # SurfaceDoor.
    #
    # The thin ones are generated: every registry entry that names a UI and no
    # LiveView (AshEnterprise.Surfaces.generated/0) gets a page from
    # AshEnterpriseWeb.SurfaceLive, routed here at its path. Adding one is a
    # registry entry, not a route. `alias: false` because the registry names
    # each LiveView in full.
    #
    # Tier 3 (docs/manifesto/06-reversibility.md): removing ash_a2ui means
    # deleting lib/ash_enterprise_web/a2ui/, this live_session, and these
    # routes. Every screen has an /admin equivalent, so nothing breaks meanwhile.
    ash_authentication_live_session :a2ui_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor,
        AshEnterpriseWeb.Tour
      ] do
      scope "/", alias: false do
        # An extension's are routed at the end of this file.
        for surface <- AshEnterprise.Surfaces.generated(),
            is_nil(AshEnterprise.Surfaces.extension(surface)) do
          live surface.path, surface.live
        end

        # A guide is a registry entry too: its page is AshEnterpriseWeb.GuideLive's.
        for guide <- AshEnterprise.Surfaces.guides() do
          live guide.path, guide.live
        end
      end

      live "/agent", AgentLive
      live "/app/mdm/golden", A2uiLive.MdmGolden

      # The same people, over a table this application owns rather than a view over the legacy
      # one. Both are live, and the pair is the demonstration. The table is written by the
      # change ledger's drain (AshEnterprise.Ledger.UserIngestion); the view's surface is made
      # live by the announcement the drain dispatches after each committed batch
      # (AshEnterprise.Ledger.UserAnnouncer).
      live "/app/directory", A2uiLive.ProjectedUsers
    end

    # --- The daily loop -------------------------------------------------------
    #
    # The operator's day. Each page is an A2UI
    # surface that the ACP server also serves (AshEnterprise.Acp), read as the
    # signed-in actor. See AshEnterpriseWeb.DailyLive.
    ash_authentication_live_session :daily_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/today", DailyLive.Today
      live "/app/explore", ExploreLive
      live "/app/calendar", DailyLive.Calendar
      live "/app/inbox", DailyLive.Inbox
      live "/app/slack", DailyLive.Slack
      live "/app/people", DailyLive.People
      live "/app/action-items", DailyLive.ActionItems
      live "/app/approvals", DailyLive.Approvals
      live "/app/accounts", DailyLive.Accounts

      # Operator-only (the registry's `:operator` door): erasure scopes and the
      # irreversible, typed-confirmation shred.
      live "/app/erasure", DailyLive.Erasure
    end

    # Lineage and the audit trail it cross-links (ADR 0012): what ran, what it
    # read and wrote, and the audit entries each run wrote. Behind the
    # registry's `:lineage` and `:audit` doors. Removable with
    # lib/ash_enterprise/lineage/, these two LiveViews and this live_session.
    ash_authentication_live_session :lineage_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/lineage", LineageLive
      live "/app/audit", AuditLive
    end

    # The execution explorer (AGT-50): one piece of work on one timeline, with the
    # diagram and detail sharing its selection. Read-only, read as the viewer.
    # Removable with AshEnterpriseWeb.ExplorerLive, this live_session and its
    # registry entry.
    ash_authentication_live_session :execution_explorer,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/explorer", ExplorerLive

      # Missions (ADR 0089) and one of them, whose run the explorer follows. Behind the
      # `ont_missions` flag: without it both answer 404.
      live "/app/missions", MissionsLive, :index
      live "/app/missions/:id", MissionsLive, :show
    end

    # Time travel (PROD-47): who a person resolved to, and what was true about
    # a subject, at any instant (`?as_of=`). Read-only. Removable with
    # AshEnterpriseWeb.TimeTravelLive, this live_session and its registry entry.
    ash_authentication_live_session :time_travel,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/time-travel", TimeTravelLive, :index
      live "/app/time-travel/people/:id", TimeTravelLive, :person
      live "/app/time-travel/subjects/:id", TimeTravelLive, :facts
    end

    # The assistant: a person's own chat with the in-zone model, its
    # read tools run as them. Its own live_session so it can be removed with
    # lib/ash_enterprise/assistant/ and AshEnterpriseWeb.AssistantLive.
    ash_authentication_live_session :assistant,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/agent", AssistantLive
      live "/app/agent/:id", AssistantLive
      # A surface the person composed in the chat and pinned (their own only).
      live "/app/mine/:id", PinnedAppLive
    end

    # --- Master data (ADR 0054) ----------------------------------------------
    #
    # The MDM demo flow's one hand-written page: the import wizard (upload a
    # CSV, map it -- draft + AI proposal, activation stays a person's act --
    # run the batch). It stays a LiveView because it uploads a file and waits
    # on a background job. Its A2UI siblings (the steward queue, golden
    # records, mappings, import batches) are in :a2ui_surfaces above.
    ash_authentication_live_session :mdm_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/mdm/import", ImportLive
    end

    ash_authentication_live_session :legacy_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/legacy-users", A2uiLive.LegacyUsers
    end

    ash_authentication_live_session :legacy_agent,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/legacy/agent", LegacyAgentLive
    end

    # Process and decision surfaces. A separate live_session from the A2UI one because these
    # need `:current_tenant` in assigns -- `ash_bpmn`'s LiveViews read it there, where the rest
    # of this application derives the tenant from the actor's context. The hook supplies it
    # rather than a second source of truth being assigned everywhere.
    #
    # Tier 3, like the surfaces above: removing ash_bpmn means deleting
    # lib/ash_enterprise_web/live/bpmn/, this live_session, and these routes.
    ash_authentication_live_session :process_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        {AshEnterpriseWeb.Bpmn.Helpers, :assign_tenant},
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/processes", Bpmn.CatalogLive, :processes
      live "/app/decisions", Bpmn.CatalogLive, :decisions
      live "/app/triggers", Bpmn.CatalogLive, :triggers
      live "/app/processes/:key/designer", Bpmn.DesignerLive
      live "/app/decisions/:key/editor", Decisions.EditorLive
      live "/app/decisions/:key/try", Decisions.TryLive
      live "/app/instances/:id", Bpmn.ViewerLive
    end

    # The showcase (AshEnterprise.Showcase): the guided tour over the credentialing
    # clinic, with its demo-only fault panel. Its own live_session so a slice can be
    # removed with its LiveView and these routes.
    ash_authentication_live_session :showcase,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/showcase/credentialing", ShowcaseLive.Credentialing
      live "/app/showcase/search", ShowcaseLive.Search
    end

    # Recovery (AshEnterpriseWeb.RecoveryLive): settle, simulate, rerun and cancel an
    # invocation, each act recorded with who and why. Behind the registry's
    # `:recovery` entry. Removable with the LiveView, this live_session and the entry.
    ash_authentication_live_session :recovery,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/recovery", RecoveryLive, :index
      live "/app/recovery/:id", RecoveryLive, :show
    end

    # Artifacts (AshEnterpriseWeb.ArtifactLive): every versioned thing in the artifact
    # registry, with its header, validation and semantic diff. Read-only, read as the
    # viewer. Behind the registry's `:artifacts` entry. Removable with the LiveView, this
    # live_session and the entry.
    ash_authentication_live_session :artifacts,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/artifacts", ArtifactLive, :index
      live "/app/artifacts/:type/:id", ArtifactLive, :show
    end

    # Model profiles (AshEnterpriseWeb.ModelProfilesLive): permitted use, readiness and
    # restrictions of each model profile. Behind the registry's `:model_profiles` entry.
    # Removable with the LiveView, this live_session and the entry.
    ash_authentication_live_session :model_profiles,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/models", ModelProfilesLive, :index
    end

    # Candidates compared (AshEnterpriseWeb.ComparisonLive, AGT-60): a suite's runs side
    # by side with safety in a lane of its own. Read-only. Behind the registry's
    # `:comparison` entry. Removable with the LiveView, this live_session and the entry.
    ash_authentication_live_session :quality_comparison,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/quality/compare", ComparisonLive
    end

    # The process flight views (PROD-10): A2UI surfaces whose diagram is a BPMN
    # process with a marker per live token, moved over the engine's PubSub
    # broadcasts. See AshEnterpriseWeb.FlightLive and
    # AshEnterprise.Process.FlightDiagram. Tier 3 like the process surfaces
    # above: they go with ash_bpmn.
    ash_authentication_live_session :flight_surfaces,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      live "/app/flights", FlightLive.Instance
      live "/app/flights/briefs", FlightLive.Briefs
      live "/app/flights/stewardship", FlightLive.Stewardship
    end

    ash_authentication_live_session :authenticated_routes do
      # in each liveview, add one of the following at the top of the module:
      #
      # If an authenticated user must be present:
      # on_mount {AshEnterpriseWeb.LiveUserAuth, :live_user_required}
      #
      # If an authenticated user *may* be present:
      # on_mount {AshEnterpriseWeb.LiveUserAuth, :live_user_optional}
      #
      # If an authenticated user must *not* be present:
      # on_mount {AshEnterpriseWeb.LiveUserAuth, :live_no_user}
    end
  end

  scope "/", AshEnterpriseWeb do
    pipe_through :browser

    # The root is the launcher rather than a landing page: this hands to /app,
    # whose live session decides what happens next (the launcher for a
    # signed-in visitor, /sign-in for anyone else).
    get "/", PageController, :root
    auth_routes AuthController, AshEnterprise.Accounts.User, path: "/auth"

    # The generated auth screens translate through the `auth` Gettext domain
    # (priv/gettext/auth.pot is ash_authentication_phoenix's template), and
    # each runs AshEnterpriseWeb.LiveLocale after its own hooks, as every other
    # live session does.
    sign_out_route AuthController, "/sign-out",
      on_mount: [AshEnterpriseWeb.LiveLocale],
      gettext_backend: {AshEnterpriseWeb.Gettext, "auth"}

    # The register page renders in every environment: the sign-in LiveView needs
    # its path configured to build its links. Registration itself is refused at the
    # action unless self-registration is on (`Changes.RefuseSelfRegistration`).
    sign_in_route register_path: "/register",
                  reset_path: "/reset",
                  auth_routes_prefix: "/auth",
                  on_mount: [
                    {AshEnterpriseWeb.LiveUserAuth, :live_no_user},
                    AshEnterpriseWeb.LiveLocale
                  ],
                  gettext_backend: {AshEnterpriseWeb.Gettext, "auth"},
                  overrides: [
                    AshEnterpriseWeb.AuthOverrides.Brand,
                    AshEnterpriseWeb.AuthOverrides,
                    Elixir.AshAuthentication.Phoenix.Overrides.Default
                  ]

    # Remove this if you do not want to use the reset password feature
    reset_route auth_routes_prefix: "/auth",
                on_mount: [AshEnterpriseWeb.LiveLocale],
                gettext_backend: {AshEnterpriseWeb.Gettext, "auth"},
                overrides: [
                  AshEnterpriseWeb.AuthOverrides.Brand,
                  AshEnterpriseWeb.AuthOverrides,
                  Elixir.AshAuthentication.Phoenix.Overrides.Default
                ]

    # Remove this if you do not use the confirmation strategy
    confirm_route AshEnterprise.Accounts.User, :confirm_new_user,
      auth_routes_prefix: "/auth",
      on_mount: [AshEnterpriseWeb.LiveLocale],
      gettext_backend: {AshEnterpriseWeb.Gettext, "auth"},
      overrides: [
        AshEnterpriseWeb.AuthOverrides.Brand,
        AshEnterpriseWeb.AuthOverrides,
        Elixir.AshAuthentication.Phoenix.Overrides.Default
      ]
  end

  # --- MCP: this application's actions as tools for external agents ------------
  #
  # This is a PRODUCT surface, not dev tooling. It exposes the same Ash actions
  # the admin UI calls, to agents acting on behalf of a real user -- see
  # docs/manifesto/05-agents-are-users.md.
  #
  # The actor is everything. An MCP endpoint reachable without one is an
  # unauthenticated API over the entire domain, so this pipeline requires a
  # bearer API key and then resolves the full authorization context, exactly as
  # the browser and JSON:API pipelines do. There is no agent-specific
  # authorization path, which is precisely why there is no agent-specific
  # authorization bug.
  #
  # The same headers as the other JSON APIs: an MCP response, a JSON body or an event
  # stream, is never a page either.
  pipeline :mcp do
    plug :accepts, ["json"]
    plug :put_api_headers
    plug AshEnterpriseWeb.Plugs.ApiDeprecation
    plug AshEnterpriseWeb.Plugs.LoadFromBearer
    plug :set_actor, :user
    plug AshEnterpriseWeb.Plugs.LoadActorContext
    plug AshEnterpriseWeb.Plugs.PutLocale
    plug AshEnterpriseWeb.Plugs.RequireActor
  end

  scope "/legacy/mcp" do
    pipe_through :mcp

    forward "/", AshAi.Mcp.Router,
      tools: [:legacy_users],
      protocol_version_statement: "2024-11-05",
      otp_app: :ash_enterprise
  end

  scope "/mcp" do
    pipe_through :mcp

    forward "/", AshAi.Mcp.Router,
      tools: [
        :list_users,
        :list_business_units,
        :list_teams,
        :list_roles,
        :list_privileges,
        :list_role_assignments,
        :assign_role,
        # Where a value came from (ADR 0078): the assistant's own `explain`, which
        # answers a value's address for any caller and refuses a record's ref
        # outside an agent run.
        :explain,
        # How to do a task here, from the approved journey runs: each answer
        # cites its run, or says why it is not proven.
        :list_journeys,
        :journeys_for_surface,
        :get_journey,
        # Governed requests (ADR 0061): ask for a band table's certification or a
        # certification's revocation; a Judgment certifier decides.
        :request_band_table_certification,
        :request_band_table_revocation
      ],
      # The server implements 2025-03-26, but many clients still negotiate
      # against the older statement. Advertising the older one keeps Claude
      # Desktop and similar working.
      protocol_version_statement: "2024-11-05",
      otp_app: :ash_enterprise
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:ash_enterprise, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: AshEnterpriseWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  # ash_agent_tools' read-only introspection tools (describe, validate, can,
  # forbidden, context, search, laws) served in-app through ash_ai's MCP router.
  # Dev only: the dependency is `only: :dev` and the adapter refuses outside
  # Mix. Same tool names as the `mix ash_agent.serve` daemon, so register one
  # or the other with an MCP client, not both (see scripts/mcp-sync.md).
  if Application.compile_env(:ash_enterprise, :dev_routes) do
    scope "/" do
      forward "/ash_agent/mcp", AshAi.Mcp.Router,
        otp_app: :ash_enterprise,
        protocol_version_statement: "2024-11-05",
        actions: [{AshAgentTools.AshAi.Tools, :*}],
        tools: [
          :ash_describe,
          :ash_validate,
          :ash_can,
          :ash_forbidden,
          :ash_context,
          :ash_search,
          :ash_laws
        ]
    end
  end

  if Application.compile_env(:ash_enterprise, :dev_routes) do
    import AshAdmin.Router

    scope "/admin" do
      pipe_through :browser

      ash_admin "/"
    end
  end

  if Application.compile_env(:ash_enterprise, :dev_routes) do
    import Clarity.Router

    scope "/clarity" do
      pipe_through :browser

      clarity "/"
    end

    # The canvas dev surface: the same dev-only boundary as /clarity, plus
    # the same signed-in gate every A2UI surface uses — the inspector
    # resolves objects (records included) under the signed-in actor, so the
    # screen must never be reachable anonymously.
    ash_authentication_live_session :canvas_dev_surface,
      on_mount: [
        {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
        AshEnterpriseWeb.LiveLocale,
        AshA2ui.World.Plug,
        AshEnterpriseWeb.SurfaceDoor
      ] do
      scope "/", AshEnterpriseWeb do
        pipe_through :browser

        live "/canvas", CanvasLive
      end
    end
  end

  # --- Surfaces an application built on this one adds (ADR 0088) ----------------
  #
  # Each extension's surfaces, at their paths (AshEnterprise.Surfaces.Extension). One live
  # session each, so entering or leaving an extension loads the page again and its skin
  # goes with it. Every page here is a registry entry, so SurfaceDoor always has a door to
  # check. Last in the file, and compared with every route above once the router is
  # compiled: an extension never serves an address or a LiveView that is already served.
  for {extension, surfaces} <- AshEnterprise.Surfaces.extensions() do
    scope "/" do
      pipe_through :browser

      ash_authentication_live_session extension,
        on_mount: [
          {AshEnterpriseWeb.LiveUserAuth, :live_user_required},
          AshEnterpriseWeb.LiveLocale,
          AshA2ui.World.Plug,
          AshEnterpriseWeb.SurfaceDoor,
          AshEnterpriseWeb.Tour
        ] do
        for surface <- surfaces do
          live surface.path, surface.live, surface.live_action
        end
      end
    end
  end

  @after_compile __MODULE__

  @doc false
  def __after_compile__(_env, _bytecode) do
    AshEnterprise.Surfaces.Extensions.refuse_served!(
      AshEnterprise.Surfaces.extensions(),
      __routes__()
    )
  end
end
