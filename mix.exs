defmodule AshEnterprise.MixProject do
  use Mix.Project

  def project do
    [
      app: :ash_enterprise,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      test_paths: test_paths(Mix.env()),
      test_load_filters: test_load_filters(Mix.env()),
      test_ignore_filters: [&playwright_file?/1],
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:ash_signals, :phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader, Clarity.CodeReloader],
      consolidate_protocols: Mix.env() != :dev,
      usage_rules: usage_rules(),
      dialyzer: dialyzer(),
      docs: docs(),
      releases: releases()
    ]
  end

  # `mix docs` exists here to validate, not to publish: nothing hosts this
  # application's API docs. Its job is the EXTRA_DOCS pattern from
  # elixir-lang/ex_doc#2272 -- route the agent-facing markdown through ex_doc's
  # extras pipeline so a reference that no longer resolves (a renamed module,
  # a function that lost an arity) warns exactly as it would in a moduledoc.
  #
  #     EXTRA_DOCS=1 mix docs --warnings-as-errors        # the agent-facing set
  #     EXTRA_DOCS='docs/adr/*.md' mix docs               # any globs, space-separated
  #
  # CI runs the first line; see docs/IRON-LAWS.md.
  defp docs do
    [
      main: "readme",
      extras: ["README.md"] ++ extra_docs(),
      # Named in prose on purpose but not linkable: each is hidden (@moduledoc
      # false or @doc false) or private in its own package. ex_doc's documented
      # escape hatch for "highlight private modules or functions without
      # warnings"; anything else that stops resolving still fails.
      skip_code_autolink_to: [
        "AshEnterprise.Application",
        "Ash.Resource.Calculation.Expression",
        "AshA2ui.LiveRenderer.handle_notification/3",
        "AshEvents.AdvisoryLockKeyGenerator.Default.uuid_to_int/1"
      ]
    ]
  end

  @agent_docs ["AGENTS.md", "CLAUDE.md", ".claude/skills/*/SKILL.md"]

  defp extra_docs do
    globs =
      case System.get_env("EXTRA_DOCS") do
        nil -> []
        "1" -> @agent_docs
        value -> String.split(value)
      end

    globs
    |> Enum.flat_map(&Path.wildcard/1)
    |> Enum.uniq()
    |> Enum.reject(&(&1 == "README.md"))
  end

  # Release configuration. See lib/ash_enterprise/release.ex for why migrations
  # run as a release command rather than a mix task.
  defp releases do
    [
      ash_enterprise: [
        include_executables_for: [:unix],
        # Bakes the ERTS into the release, so the runtime image needs no Erlang
        # installed and cannot drift from what the release was built against.
        include_erts: true,
        steps: [:assemble, &copy_control_file/1, &copy_ontology_file/1, :tar]
      ]
    ]
  end

  # The freshness sweep and the audit package read the control file, `docs/controls.json`
  # (`AshEnterprise.Compliance.FreshnessSweepWorker.controls_file/0`). A release has no
  # docs directory and runs from its own root, so the file is copied into the release's
  # priv, where the worker looks when the configured path is not there. Without it every
  # criterion sweeps as unknown, with `control_file_missing`, whatever evidence exists.
  @doc false
  def copy_control_file(%Mix.Release{} = release) do
    vsn = release.applications |> Map.fetch!(:ash_enterprise) |> Keyword.fetch!(:vsn)

    target =
      Path.join([
        release.path,
        "lib",
        "ash_enterprise-#{vsn}",
        "priv",
        "compliance",
        "controls.json"
      ])

    File.mkdir_p!(Path.dirname(target))
    File.cp!("docs/controls.json", target)
    release
  end

  # The ontology overlay is generated from the semantic manifest by
  # `mix ash_ontology.overlay` (a dev/test dependency, so the file is
  # the carrier). A release has no docs directory, so it travels the same way
  # the control file does: into the release's priv.
  @doc false
  def copy_ontology_file(%Mix.Release{} = release) do
    vsn = release.applications |> Map.fetch!(:ash_enterprise) |> Keyword.fetch!(:vsn)

    target =
      Path.join([
        release.path,
        "lib",
        "ash_enterprise-#{vsn}",
        "priv",
        "ontology",
        "ontology.json"
      ])

    File.mkdir_p!(Path.dirname(target))
    File.cp!("docs/ontology.json", target)
    release
  end

  # Configuration for `mix usage_rules.sync`, which gathers the `usage-rules.md`
  # files shipped inside our dependencies into AGENTS.md and generates Claude
  # skills from them.
  #
  # AGENTS.md is read into every agent's context on every session, so its size
  # is a standing cost, not a one-time one. The three biggest and most
  # specialized extensions -- ash_a2ui (a whole UI protocol, deliberately
  # isolated per docs/adr, and split into ash_a2ui:<topic> sub-rules meant for
  # on-demand lookup rather than always-on reading), ash_events (our audit
  # trail, whose day-to-day guidance is already covered by the
  # audit-and-telemetry skill), and ash_ai -- are linked instead of inlined
  # (`link: :markdown`), the pattern the usage_rules package itself recommends
  # once a synced file gets too big. That trades ~130k characters of
  # always-loaded content for a one-line pointer per topic; the full text is
  # still one file-read away, and is inlined in full inside the `ash-framework`
  # skill below for whenever an agent is actually working with one of them.
  #
  # Only what nearly every task touches stays inlined: :ash, ash_postgres,
  # ash_phoenix, ash_oban, phoenix, the elixir/otp rules and the iron laws.
  # Everything else is linked, including rule sets that are merely set up once
  # and rarely revisited (ash_authentication, reactor, igniter, the GraphQL and
  # JSON:API extensions, ash_money, ash_credo). AGENTS.md must stay under
  # 150,000 bytes -- scripts/usage-rules-check.sh fails CI above that -- and
  # linking another package here is the lever when it creeps up. Because
  # inlining vs. linking is set per-package below rather than through the
  # `~r/^ash_/` catch-all, a new ash_* dependency needs a line added here to
  # appear in AGENTS.md -- it will still appear automatically in the
  # `ash-framework` skill either way, so nothing is silently missing.
  #
  # NOTE: usage_rules 1.0 REMOVED the old CLI flags (`--all`, `--inline`,
  # `--link-to-folder`). Everything is configured here now, and
  # `mix usage_rules.sync` takes no arguments. Tutorials showing those flags
  # predate 1.0 and will not work.
  defp usage_rules do
    [
      file: "AGENTS.md",
      usage_rules: [
        :ash,
        {:ash_a2ui, link: :markdown},
        # Both are process/decision modelling rules that only matter when working on a
        # diagram or a decision table, so they are linked rather than inlined -- the same
        # trade the note above describes for the other large extensions.
        {:ash_bpmn, link: :markdown},
        {:ash_decisions, link: :markdown},
        {:ash_ai, link: :markdown},
        {:ash_authentication, link: :markdown},
        {:ash_credo, link: :markdown},
        {:ash_events, link: :markdown},
        {:ash_events_chain, link: :markdown},
        {:ash_graphql, link: :markdown},
        {:ash_json_api, link: :markdown},
        {:ash_money, link: :markdown},
        :ash_oban,
        :ash_phoenix,
        :ash_postgres,
        # Linked rather than inlined, on the same reasoning as ash_a2ui and
        # ash_events: it is a large, specialized rule set that matters only when
        # somebody is touching the legacy mapping, and AGENTS.md is read into
        # every session whether or not anyone is.
        {:ash_strangler, link: :markdown},
        # Specialised: matters only when declaring or changing a provider's operations
        # or its webhook ingress.
        {:ash_operations, link: :markdown},
        # Matters only when adding or changing a `sensitive?` attribute or a greenmask block.
        {:ash_greenmask, link: :markdown},
        {:ash_open_lineage, link: :markdown},
        # The rest of the first-party extensions, linked for the same reason.
        # ash_events_projections is absent on purpose: it reaches this app only
        # through ash_compliance, and no code here configures or calls it.
        {:ash_acp, link: :markdown},
        {:ash_agent, link: :markdown},
        {:ash_signatures, link: :markdown},
        {:ash_compliance, link: :markdown},
        {:ash_discrete_business_events, link: :markdown},
        {:ash_evidence, link: :markdown},
        {:ash_judgments, link: :markdown},
        {:ash_mdm, link: :markdown},
        {:ash_platform, link: :markdown},
        {:ash_provenance, link: :markdown},
        {:ash_rules, link: :markdown},
        {:ash_journeys, link: :markdown},
        {:ash_acceptance, link: :markdown},
        {:ash_ontology, link: :markdown},
        {:ash_versions, link: :markdown},
        # The DSL framework under ash, pinned to the fork carrying the
        # compile-time race fix (BLEEDING-EDGE section 1). Linked: its rules
        # matter when writing a Spark extension or debugging DSL state — as
        # the 3.40.0 adaptation showed — not day to day.
        {:spark, link: :markdown},
        # Specialised: matters only when proposing candidate declarations from
        # recorded evidence (ADR 0096) — a pure kernel, no Ash surface.
        {:ash_induction, link: :markdown},
        :phoenix,
        {:igniter, link: :markdown},
        {:reactor, link: :markdown},
        :elixir,
        # `:otp` aliases to the same `usage_rules` package as `:elixir` (both
        # are sub-rules of it); without `main: false` here its shared
        # top-level doc gets inlined twice.
        {:otp, main: false},
        # In-house dev tooling rules (incl. the iron-laws sub-rule); `main:
        # false` keeps its top-level doc out — we only want the sub-rules.
        {:ash_agent_tools, main: false}
      ],
      skills: [
        location: ".claude/skills",
        package_skills: [:ash],
        build: [
          "ash-framework": [
            description:
              "Use when writing or modifying Ash resources, domains, actions, policies, or extensions.",
            usage_rules: [:ash, :spark, ~r/^ash_/]
          ],
          "phoenix-web": [
            description: "Use when working on LiveViews, controllers, components, or the router.",
            usage_rules: [:phoenix, :ash_phoenix]
          ]
        ]
      ]
    ]
  end

  # Dialyzer is deliberately advisory here -- see
  # docs/manifesto/07-what-we-do-not-have.md#4-dialyzer-certainty. Spark builds
  # resources through heavy macro expansion and there is no official guidance
  # for running Dialyzer against it, so the ignore file is seeded empirically.
  defp dialyzer do
    [
      # `ash_agent_tools` is now a runtime dependency, but its modules still
      # reach the PLT only by listing it: without it, every call into the dep
      # reports unknown_function. Listing it
      # here both adds it to the PLT and changes the PLT hash (which covers
      # mix.lock plus this app list -- never dep beam contents, so dep-side code
      # changes still need `mix dialyzer.clean` to be picked up).
      plt_add_apps: [:mix, :ex_unit, :ash_agent_tools],
      plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
      ignore_warnings: ".dialyzer_ignore.exs",
      list_unused_filters: true
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {AshEnterprise.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [
        precommit: :test,
        "precommit.full": :test,
        "test.changed": :test,
        "test.durability": :test,
        "test.browser": :test,
        # The Playwright tier tests the dev server, so it runs in dev.
        "test.playwright": :dev,
        # The report reads the `:playwright` configuration for the screenshot
        # and trace directories, and only config/test.exs sets it.
        "ash_browser_tests.report": :test,
        "ash_enterprise.assistant.eval": :test,
        "ash_enterprise.site_routes": :test
      ]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      # NOTE: salad_ui is deliberately NOT a dependency. SaladUI 1.0 declares
      # `igniter` as a plain runtime dependency, which is incompatible with the
      # `only: [:dev, :test]` restriction we put on igniter below -- adding it
      # forces a code generation tool that writes files to disk into production
      # releases. SaladUI is shadcn-style (it copies component source into your
      # project), so the intended path is to vendor the components you want from
      # a scratch project into lib/ash_enterprise_web/components/.
      # See docs/adr/0006-design-system.md.
      #
      # {:salad_ui, "~> 1.0"},

      {:ash_credo, "~> 0.17", only: [:dev, :test], runtime: false},

      # The ontology overlay and the model map (ADR 0081): the generator and the
      # runtime reader are package code; this application declares the source.
      # First-party, public on GitHub, not yet on Hex; pinned by ref until a
      # release exists (BLEEDING-EDGE section 2).
      {:ash_ontology,
       github: "lukegalea/ash_ontology",
       ref: "4691ce2b3d833bfa6486501a6a229d3402d77ce5",
       override: true},
      {:ash_cloak, "~> 0.3"},

      # Read-only Ash introspection for coding agents, and the code subjects
      # the engineering standards are judged over (`AshEnterprise.Standards`,
      # compiled only when this dependency is loaded, so in dev and test).
      # First-party, public on GitHub and not yet on hex; mix.lock pins the SHA.
      # Tracks master since PR #34 (the domain map generator) merged.
      # Runtime, not dev/test: the sleep pass mines the laws corpus through
      # AshAgentTools.Laws.Induction inside the Oban cron.
      {:ash_agent_tools, github: "lukegalea/ash_agent_tools"},

      # Docs as a validator, not a publication: see the EXTRA_DOCS note above
      # `docs/0`.
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},

      # BEAM runtime inspection for the observability plane's dev loop: recon
      # for deep-dive process/memory questions, observer_cli for a terminal
      # view of the supervision tree (process labels land there too). Dev-only:
      # diagnosing the VM is a dev activity; releases carry neither.
      {:recon, "2.5.6", only: :dev},
      {:observer_cli, "~> 2.0", only: :dev},

      # Saga orchestration. Reactor arrives transitively via ash, but is declared
      # directly because we use it as an architectural component (Ash.Reactor for
      # transactional workflows with compensation) and because usage_rules only
      # gathers rules for direct dependencies.
      {:reactor, "~> 1.0"},

      # --- The unreleased first-party packages ----------------------------------
      #
      # Every dependency that is not a plain Hex release -- these, the forks
      # (ash_events below; boxic_dmn via ash_decisions) and any `override:` --
      # is listed in docs/BLEEDING-EDGE.md with its path back to Hex.
      # `bleeding_edge_doc_test.exs` fails if one is added without a row there.
      #
      # Not on hex yet, so these are git dependencies on public GitHub repos: a
      # fresh clone fetches them with no credentials, and CI's cold-clone check
      # (the `quick` job) fails if that stops being true. They track their own
      # `main` with no `ref:`. `mix.lock` holds the exact SHA, so it is the lock that makes a
      # build reproducible and the lock that has to be committed with any
      # change; a `ref:` would only pin what a branch name resolves to, which is
      # the part that goes stale. Bump them together with
      # `mix deps.update <names>`, then run `mix ash.codegen --check`: a package
      # that adds columns to a resource the host owns (ash_bpmn, ash_decisions)
      # needs a generated host migration.

      # --- Declarative, agent-renderable UI (A2UI protocol) --------------------
      # Tier 3 in docs/manifesto/06-reversibility.md: confined to
      # lib/ash_enterprise_web/a2ui/ so removing it is a deletion, not a
      # refactor. ADR 0033 records the experience layer's adoption.
      {:ash_a2ui, github: "lukegalea/ash_a2ui"},
      # Journeys (lib/ash_enterprise/journeys/): how a persona reaches a goal,
      # declared once, walked by the browser tier and published from approved
      # runs. Not test-only: the declarations compile with the app.
      # `override: true`: ash_acceptance declares it pinned by ref; this app's
      # mix.lock pins it.
      # GAP: a library pin by ref forces hosts to override (lukegalea/ash_acceptance#12)
      {:ash_journeys, github: "lukegalea/ash_journeys", override: true},
      # Acceptance criteria, evidence compilation and the certification rules (JRN-91).
      # No `ref:` and no override: ash_judgments declares it the same way (optional, for
      # its acceptance judge), so this app's mix.lock pins the commit.
      {:ash_acceptance, github: "lukegalea/ash_acceptance"},
      # IANA zone data for the daily-loop surfaces' wall clock
      # (`AshEnterprise.Platform.LocalTime`). Already in the lock through
      # boxic_feel; declared because this app calls it directly.
      {:tz, "~> 0.28"},

      # --- Strangler-fig migration of the legacy schema ------------------------
      # First-party (ADR 0009), and used here for the read model over
      # `legacy.*` plus the notification bridge that makes a legacy write
      # visible to LiveView. See docs/plans/ash-strangler-in-reference-app.md.
      {:ash_strangler, github: "lukegalea/ash_strangler"},
      # Declared provider operations over Req (ADR 0063): the credential registry's
      # connector and the provider webhook ingress. Pinned by ref — publish to Hex, then
      # bump.
      {:ash_operations,
       github: "lukegalea/ash_operations",
       ref: "11e18d701e64cb4c91fa0f51625ffbadad4dba52",
       override: true},
      # GitHub's declared operations pack: the REST API's OpenAPI document vendored and
      # pinned by sha-256, the provider's transport and the `AshOperationsGithub.Api`
      # macro (`AshEnterprise.Compliance.GithubApi` uses it). Pinned by ref — publish to
      # Hex, then bump.
      {:ash_operations_github,
       github: "lukegalea/ash_operations_github",
       ref: "8f9430ac12f485c0b7ede6ca543da7a6ff007adf",
       override: true},
      # The version pages' framework (`AshEnterprise.Artifacts` is the host's registry over
      # `AshVersions.Registry`) and temporal history through as-of reads. mix.lock pins the SHA.
      {:ash_versions,
       github: "lukegalea/ash_versions",
       ref: "1534277676619c684de31675c28afbf4e7d5fa6f",
       override: true},
      # ADR 0032: the greenmask config is generated from the `greenmask` blocks
      # the platform base enables on every resource. Metadata only, no runtime;
      # `mix ash_greenmask.gen.config --check` gates drift.
      {:ash_greenmask, github: "lukegalea/ash_greenmask"},
      # Wave 2 (ADR 0062): the Solverl adapter for the planning kernel's
      # MiniZinc backend. Governance is prlimit + Solverl timeouts (ADR 0062 §6).
      {:solverl, "~> 1.1"},
      # Extracted planning kernel (ADR 0062): fragments, backend behaviour, IR, validators.
      {:ash_planning, github: "lukegalea/ash_planning"},
      # ADR 0012: OpenLineage emission from action notifications.
      # ash_planning Wave 1 (PLN-3): pinned to the snapshot value contract
      # (Snapshot + RFC 8785 CanonicalJSON + digest-only facet) reconciled to
      # the #147 extraction vocabulary as 205d072f; floating on main ends here.
      # 0.2.2 (c35de0bc): snapshot purposes read :extra_snapshot_purposes app
      # env at call time — hosts extend without patching the library.
      # 911f0951: adds Snapshot.recheck/2 (the planning fence's comparison) and
      # the :mapping definition kind; additive.
      # d96ea73e: settings are read through ScopedEnv.get_env/3, so a test can
      # override them for its own process tree; additive.
      # BIZEV declares the same dep unpinned; the first-party pin wins tree-wide
      # (additive releases only — BIZEV's run_id/3 API is unchanged).
      {:ash_open_lineage,
       github: "lukegalea/ash_open_lineage",
       ref: "d96ea73e7114d330a0744bde2c6b01c657c123e0",
       override: true},
      # ADR 0051: the business-event ledger (BIZEV). Its `:ledger` resource
      # macro is instantiated on the platform base as
      # `AshEnterprise.BusinessEvents.Ledger`; events are derived from the
      # canonical store's writes.
      {:ash_discrete_business_events, github: "lukegalea/ash_discrete_business_events"},
      # ACP server wire adapter; `AshEnterprise.Acp` is the host seam.
      {:ash_acp, github: "lukegalea/ash_acp"},

      # --- Rules engine and the compliance plane it powers ---------------------
      # `ash_rules` is the serializable rule IR, fact-schema DSL and evaluator
      # seam; `ash_compliance` compiles catalogs/profiles/waivers into
      # immutable, content-hashed bundles and projects findings out of an
      # event log. The KYC vertical slice (ADR 0035) is the consumer: rules in
      # `AshEnterprise.Compliance.KycRules`, the program seeded by
      # `AshEnterprise.Compliance.Seeds`, findings projected by
      # `AshEnterprise.Compliance.Projector`. `ash_events_projections` (the
      # projector engine) arrives transitively through `ash_compliance` and is
      # configured under its own :ash_events_projections key.
      {:ash_rules, github: "lukegalea/ash_rules"},
      # Pinned by ref — publish to Hex, then bump. The ref is the merge of
      # lukegalea/ash_compliance#76: configuration is read through ScopedEnv.get_env/3,
      # so a test can override it for its own process tree. Since #72 a compile that would leave a rule to the order of
      # the rule sets is refused, and a shared set's next revision retires the one in
      # force. Since #71 the bundle page shows those cases and
      # `AshEnterprise.Compliance.RuleTrial` stores them. Since #69 the same rules always get the same hash, which a trial compares. `AshCompliance.Authorship` asks
      # `AshEnterprise.Compliance.Authorship` who wrote a rule set and who puts it into
      # force, and `AshCompliance.ReadScope` asks `AshEnterprise.Compliance.ReadScope`
      # whose rows a read gets.
      {:ash_compliance,
       github: "lukegalea/ash_compliance",
       ref: "b8a19e9fe1bdbfab3681551e740ae4663165333a",
       override: true},

      # --- The judgment substrate (System One) ---------------------------------
      # Questions declared and answered by in-zone instruments: the registry,
      # the ledger fragments, calibration — and the instrument profiles this
      # host wires in `config/runtime.exs`. First-party tier 3
      # (docs/manifesto/06-reversibility.md); zones and profiles are host
      # configuration, never code (ADR 0042; S1-23: nothing model-specific in
      # code). The host's residency policy lives in
      # `AshEnterprise.Zones.ResidencyPolicy` and is registered under
      # `:residency_policy`.
      # Tracks the default branch (main) for the facts temporal-swap
      # (AST-147/148: the TemporalFragment + the equivalence battery); mix.lock
      # pins the SHA. 0.x while hosts soak. Declared without `branch:` so it
      # matches ash_agent_tools' optional declaration of the same repository:
      # Mix treats a differing `branch:` as a diverged dependency.
      {:ash_judgments, github: "lukegalea/ash_judgments"},

      # --- The evidence pipeline substrate (System One adjudication) -----------
      # Document versions, addressed atoms, candidate sets, packets and the
      # assertion fragment the adjudication orchestrator composes (AST-51a;
      # pinned by ref, docs/BLEEDING-EDGE.md section 2). Same 0.x first-party
      # declaration as ash_judgments: package-owned records, host-owned
      # orchestration — the orchestrator (AST-152) is this application's code,
      # the records are the package's. The package never calls an instrument;
      # this host supplies the judge actions and the embeddings.
      {:ash_evidence,
       github: "lukegalea/ash_evidence",
       ref: "db993068bd107384373d98542598d9aff4056683",
       override: true},
      # The value-explanation contract (ADR 0078): addresses, PROV-DM steps, typed gaps.
      # ash_judgments and ash_evidence depend on it; declared here so the host pins one source.
      {:ash_provenance, github: "lukegalea/ash_provenance"},

      # --- The paper kernel ----------------------------------------------------
      # Deterministic PDF documents from Ash data: schemas naming read paths,
      # host-owned Typst layouts, typed themes, a run fragment with the two
      # status axes (render / read-back), and `mix paper.lock` for the host's
      # declared schemas and layouts. Pinned by ref while the API settles
      # (docs/BLEEDING-EDGE.md has the row). The wiring lives in
      # AshEnterprise.Documents.
      {:ash_paper,
       github: "lukegalea/ash_paper", ref: "aceece6fbad97ef1e24593efd763b8696e71ee59"},

      # --- Business processes and the decisions they route on ------------------
      # The other half of ADR 0009. `ash_bpmn` compiles a BPMN document into an
      # immutable versioned graph and executes it with a token interpreter over
      # Postgres and Oban; `ash_decisions` holds DMN decisions as versioned Ash
      # resources over a native Elixir DMN engine, and is what a business rule
      # task in a process resolves to.
      #
      # They are two packages rather than one on purpose: `ash_bpmn` reaches a
      # decision through a configured `AshBpmn.DecisionResolver` and never
      # depends on this one, so a host can adopt the engine with a hand-written
      # resolver, or adopt decisions with no process engine at all and serve
      # pricing rules over JSON:API.
      #
      # NOTE: `ash_decisions` brings `boxic_dmn`, which validates DMN documents
      # by shelling out to `xmllint` -- so `libxml2` is a runtime dependency of
      # this application. See `devenv.nix` and the boot check in
      # `AshEnterprise.Application`.
      {:ash_bpmn, github: "lukegalea/ash_bpmn"},
      {:ash_decisions, github: "lukegalea/ash_decisions"},

      # --- The platform base (ADR 0096) ------------------------------------------
      # The base resource builder, the grant union's checks and policy set and the
      # actor context machinery. This application declares its base, system actors
      # and actor context through it, and keeps every concrete resource.
      {:ash_platform, github: "lukegalea/ash_platform"},

      # --- Master data management (ADR 0054; roadmap mdm) ----------------------
      # `ash_mdm` builds on `ash_discrete_business_events` (declared above for
      # the ledger; MDM uses its temporal SourceRecord landing too): versioned
      # schema mappings as data, deterministic entity resolution with
      # rules-as-data, survivorship and non-destructive merge over golden
      # records. An ADR 0009-family resource macro — the host instantiates it
      # on its own platform base and keeps its policies.
      {:ash_mdm, github: "lukegalea/ash_mdm"},

      # --- The agent runtime (ADR 0056) -----------------------------------------
      # Fragments, one extension and host behaviours for governed invocations
      # and durable agent runs. The host instantiates every resource on its own
      # platform base and owns tenancy, policies, approvals and triggers. A git
      # dependency only: the Hex name `ash_agent` belongs to an unrelated
      # project, so there is no path to a Hex release (docs/BLEEDING-EDGE.md).
      # `ref:` pins the merge of lukegalea/ash_agent#102 (the run-readings gatherer, `AshAgent.Run.Readings`, an evidence fragment and a span store fragment), after #100 (the pure rules of a review packet, `AshAgent.ReviewPacket`, and the four roles as agents, `AshAgent.Roles.Agent`), after #99 (configuration read through
      # `ScopedEnv.get_env/3`, so a test can override it for its own process tree), after #97 (`changes_access?` and `migration?` on an effect), after #96 (the code revision, policy version and evaluator suite a mission records at approval), after #91 (the write footprint of #90, a bulk-run destroy listed as a destroy), after #87 (`AshAgent.Install`), after #86's
      # workspace, tool call, checkpoint and objection fragments, #89 and #88's checks of a
      # tool's result before the model reads it (`AshAgent.ResultCheck`), #82's
      # person's review of one mission criterion (`AshAgent.Mission.Review`),
      # #81's optional agent `label`, #74's mission account, #69's bounded delegation
      # (`AshAgent.Delegation`) and #67's `pause` and `resume`. It also has the host run facets
      # (`config :ash_agent, :open_lineage_run_facets`); `mix.lock` records it.
      # `override: true` because `ash_ontology` also requires `ash_agent`
      # unpinned, and a full re-resolve (a new dependency, say) refuses the
      # ref/no-ref disagreement; the pin itself is deliberate (#349).
      {:ash_agent,
       github: "lukegalea/ash_agent",
       ref: "4c079592c38c2f1d775424b4c457888f5e7e538c",
       override: true},

      # --- Signatures (ADR 0074) -------------------------------------------------
      # Fragments for a signing request over hashed document versions, its
      # signers, an append-only event log and a completion record, with a
      # provider behaviour and in-platform and upload providers. The host
      # instantiates them on its own platform base. mix.lock pins the SHA.
      {:ash_signatures, github: "lukegalea/ash_signatures"},

      # --- Observability -------------------------------------------------------
      # Ash.Tracer -> OpenTelemetry -> OTLP. opentelemetry_ash is thin (0.1.x);
      # expect to extend it. See docs/manifesto/07-what-we-do-not-have.md.
      {:opentelemetry, "~> 1.5"},
      {:opentelemetry_api, "~> 1.4"},
      {:opentelemetry_exporter, "~> 1.8"},
      {:opentelemetry_ash, "~> 0.1"},
      {:opentelemetry_phoenix, "~> 2.0"},
      {:opentelemetry_ecto, "~> 1.2"},
      # The runtime observability package this repository publishes (telemetry/).
      {:ash_enterprise_telemetry, path: "telemetry"},
      # The symbolic-induction kernel, its own repository now (lukegalea/ash_induction):
      # zero-dependency, pure search over closed IRs. Override: ash_agent_tools
      # scopes the same kernel dev/test; the host runs the sleep pass in prod,
      # so this declaration wins.
      {:ash_induction, github: "lukegalea/ash_induction", override: true},
      # Configuration reads a test can override for its own process tree, so a
      # test that switches a setting can run async (`ScopedEnv.get_env/3` in lib,
      # `ScopedEnv.Test.put_env/3` in the test). Pinned by tag until a Hex release.
      {:scoped_env, github: "lukegalea/scoped_env", tag: "v0.1.0"},
      # The browser tier (`mix test.browser`, test/e2e): real Chromium against
      # the endpoint, with each test asserting the trace it produced. The
      # sibling package, by path as the telemetry one is — this repository is
      # its home, and a path dependency is the one arrangement where the
      # package and its first host cannot drift apart.
      {:ash_browser_tests, path: "ash_browser_tests", only: :test},
      # The Playwright tier (`mix test.playwright`, test/playwright): the specs
      # ported from Playwright Test, on the client Fluffy drives the browser tier
      # with. In dev too, because that tier runs against the dev server.
      {:playwright, "~> 1.65.1", hex: :playwright_ex, only: [:dev, :test]},

      # --- Static analysis -----------------------------------------------------
      # Dialyzer runs NON-BLOCKING in CI: there is no official guidance for
      # Dialyzer against Spark-generated code and it emits spurious warnings.
      # See docs/manifesto/07-what-we-do-not-have.md#4-dialyzer-certainty.
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:sobelow, "~> 0.14", only: [:dev, :test], runtime: false},
      {:ex_money_sql, "~> 2.0"},
      {:hammer, "~> 7.0"},
      {:tidewave, "~> 0.8", only: [:dev]},
      {:ash_diagram, "~> 0.2"},
      {:clarity, "~> 0.6"},
      {:cinder, "~> 0.17"},
      {:ash_money, "~> 0.2"},
      {:usage_rules, "~> 1.0", only: [:dev]},
      # ash_ai 0.8 pulled req_llm in as a hard dependency; 1.0 makes it optional.
      # The interpreter calls ReqLLM directly (key resolution, model selection),
      # so the application owns the declaration now -- and an undeclared
      # transitive dependency would sit outside our own lock discipline, which
      # is how an advisory goes unnoticed.
      {:ash_ai, "~> 1.5"},
      {:req_llm, "~> 1.7"},
      {:oban, "~> 2.0"},
      # ImportLive's CSV parsing: RFC4180-correct, zero transitive deps.
      {:nimble_csv, "~> 1.2"},
      {:open_api_spex, "~> 3.0"},
      {:ash_state_machine, "~> 0.2"},
      # FORK -- see docs/BLEEDING-EDGE.md for its path back to Hex.
      # Upstream main, which carries ash_events#113 (record_as_of?: a temporal
      # write's as_of on its event, restored on replay) and is unreleased, plus
      # one fix: a data layer's {:error, :no_rollback, error} surfaces as an
      # error instead of crashing the wrapper. `override: true` because
      # ash_judgments and ash_discrete_business_events declare it too, and one
      # package cannot resolve from both Hex and git.
      {:ash_events, github: "lukegalea/ash_events", branch: "main-no-rollback", override: true},
      # The audit log's hash chain: the chain and immutability triggers, the verifier
      # that reads the hot log and its archive as one chain, and the verified move to
      # the archive (`AshEnterprise.Audit.EventLog`, `ArchivedEvent`, `ArchiveRun`).
      {:ash_events_chain, github: "lukegalea/ash_events_chain"},
      {:ash_archival, "~> 2.0"},
      # FORK -- see docs/BLEEDING-EDGE.md for its path back to Hex.
      # AshOban.Signals delivery gains `default_actor:` (ash-project/ash_oban#232).
      # `override: true` because ash_agent declares it from Hex too.
      {:ash_oban,
       github: "lukegalea/ash_oban",
       ref: "1cadb5f17d5e0ba0c0389355737f474783eb6803",
       override: true},
      {:ash_graphql, "~> 1.0"},
      {:ash_json_api, "~> 1.0"},
      {:bcrypt_elixir, "~> 3.0"},
      {:picosat_elixir, "~> 0.2"},
      # Runtime: ash_agent_tools (a runtime dep since the sleep pass) uses it in
      # prod for the semantic-edit splices.
      {:sourceror, "~> 1.8"},
      {:ash_admin, "~> 1.0"},
      {:ash_authentication_phoenix, "~> 2.0"},
      {:ash_authentication, "~> 4.0"},
      # OVERRIDE -- see docs/BLEEDING-EDGE.md. ash_authentication 4.x caps
      # assent below 0.3, and EEF-CVE-2026-117656 is fixed only in 0.3.2;
      # drop when an ash_authentication release accepts it.
      {:assent, "~> 0.3.2", override: true},
      {:ash_postgres, "~> 2.0"},
      {:ash_phoenix, "~> 2.0"},
      # Declared directly for the usage-rules link (mix.exs's usage_rules/0
      # needs a direct dependency); resolved transitively before. 2.7.12
      # carries the compile-time DSL-state race fix (spark#311).
      {:spark, "~> 2.7"},
      {:ash, "~> 3.34"},
      {:igniter, "~> 0.6", only: [:dev, :test]},
      {:phoenix, "~> 1.8.9"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.9.1"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:swoosh, "~> 1.16"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:jsv, "~> 0.26"},
      {:yaml_elixir, "~> 2.11"},
      {:dns_cluster, "~> 0.3.1"},
      {:bandit, "~> 1.5"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # The durability switch is read by config/test.exs, so the config is loaded again once it is
  # set. Setting the variable on the command line (`ASH_ENTERPRISE_DURABILITY=1 mix test`) does
  # the same without dropping a leftover database first.
  defp enable_durability(_args) do
    System.put_env("ASH_ENTERPRISE_DURABILITY", "1")
    Mix.Task.rerun("loadconfig")
  end

  # `mix test.playwright [paths] [mix test options]`: the specs ported from Playwright Test
  # (test/playwright), against the dev server in this node, which Playwright Test's webServer
  # started with `mix phx.server`. So it does what that task does, on E2E_PORT (4100 by
  # default, so it never tests a server already on 4000), and runs `mix test` in dev, where
  # `test_paths` is test/playwright. Prepare the database with `bash scripts/setup-playwright.sh`.
  # MIX_ENV is set so `mix test` does not warn about the environment.
  defp test_playwright(args) do
    System.put_env("E2E_PLAYWRIGHT", "1")
    System.put_env("PORT", System.get_env("E2E_PORT", "4100"))
    System.put_env("MIX_ENV", to_string(Mix.env()))
    Application.put_env(:phoenix, :serve_endpoints, true, persistent: true)
    Mix.Tasks.Test.run(args)
  end

  # test/playwright is the Playwright tier's, which runs only in dev (`mix test.playwright`):
  # the test environment neither loads it nor warns about it.
  defp test_paths(:dev), do: ["test/playwright"]
  defp test_paths(_env), do: ["test"]

  defp test_load_filters(:dev), do: [&String.ends_with?(&1, "_test.exs")]

  defp test_load_filters(_env),
    do: [&(String.ends_with?(&1, "_test.exs") and not playwright_file?(&1))]

  defp playwright_file?(file), do: String.starts_with?(file, "test/playwright/")

  # `mix test.browser [paths] [mix test options]`: the package's runner, which
  # allocates a free port and sets E2E, E2E_PORT and PORT for a child `mix test`.
  # The paths go first — the runner reads its own switches up to the first
  # positional argument.
  defp test_browser(args) do
    {paths, opts} = Enum.split_with(args, &String.starts_with?(&1, "test/"))
    paths = if paths == [], do: ["test/e2e"], else: paths

    Mix.Task.run(
      "ash_browser_tests.test",
      ["--assets", "assets.build", "--assets-env", "test"] ++ paths ++ opts
    )
  end

  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    # What `test` does before it runs anything: the database exists, the legacy
    # schema is there, Ash has migrated it. `test.changed` does the same so
    # `ast.check` finds the database it boots the app against even when no test
    # file is selected.
    #
    # `--no-ledger`: the legacy seed commits outside the sandbox on every run, and
    # nothing would ever drain the change events it leaves.
    prepare_test_db = [
      "ecto.create --quiet",
      "ash_enterprise.legacy.setup --no-ledger",
      "ash.setup --quiet"
    ]

    # Everything `precommit` runs except the tests and the check after them.
    precommit_static = [
      "compile --warnings-as-errors",
      "deps.unlock --unused",
      "format",
      "cmd scripts/iron-laws.sh"
    ]

    [
      # `ash_enterprise.legacy.setup` before every migrate, and after the database
      # exists. The strangler migration declares a VIEW over `legacy.users`, so
      # it cannot run against a database where that table has never been created
      # -- it fails on `CREATE VIEW` with "relation legacy.users does not exist".
      # This is the one place the simulated legacy schema has to be sequenced by
      # hand, and it is sequenced here rather than inside a migration on purpose:
      # a migration that created `legacy.*` would make Ash the owner of a schema
      # the whole exercise depends on Ash NOT owning. See priv/legacy/README.md.
      setup: [
        # First and instant: even a setup that fails later leaves the commit hook and the
        # pre-push gate installed (.githooks/README.md).
        "cmd bin/install-hooks",
        "deps.get",
        "ecto.create --quiet",
        "ash_enterprise.legacy.setup",
        "ash.setup",
        "assets.setup",
        "assets.build",
        "run priv/repo/seeds.exs"
      ],
      "ecto.setup": [
        "ecto.create",
        "ash_enterprise.legacy.setup",
        "ecto.migrate",
        "run priv/repo/seeds.exs"
      ],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: prepare_test_db ++ ["test"],
      # The test files this change affects (scripts/changed-tests.exs), not the
      # suite. The suite is CI's job: sharded over 26 runners it takes about 25
      # minutes, and on one machine it takes hours (ship-a-change skill).
      "test.changed": prepare_test_db ++ [&test_changed/1],
      # The durability tier (docs/DURABILITY-TESTS.md): switch the run off the SQL sandbox onto
      # a database of its own, drop whatever a killed earlier run left of it, then run `test`,
      # which creates and migrates it. The suite drops it again when it ends.
      "test.durability": [&enable_durability/1, "ecto.drop --quiet --force-drop", "test"],
      # The browser tier. The runner allocates a free port and sets E2E, E2E_PORT
      # and PORT for a child `mix test`, so the endpoint serves for this tier and
      # stays `server: false` for every other. Assets build in :test, so the tier
      # compiles one environment rather than two — without the compiled CSS,
      # elements the page hides are visible and locators become ambiguous.
      "test.browser": &test_browser/1,
      # The Playwright tier: the dev server in this node, and `mix test` on test/playwright.
      "test.playwright": &test_playwright/1,
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind ash_enterprise", "esbuild ash_enterprise"],
      "assets.deploy": [
        "tailwind ash_enterprise --minify",
        "esbuild ash_enterprise --minify",
        "phx.digest"
      ],
      # ast.check gates the agent-facing surface: the usage-rules links in
      # AGENTS.md and the action contracts agents call.
      # The local gate: the static checks, the tests this change affects, then
      # ast.check. Not the suite, which is CI's (`mix precommit.full` runs it).
      # ast.check is last so `test.changed` has already prepared the database
      # that booting the app for it needs. See docs/AST-CHECK.md.
      #
      # scripts/iron-laws.sh runs the laws judge over what this change adds and
      # over the tree against its reviewed baseline. It sets MIX_ENV=dev for
      # the judge itself. See docs/IRON-LAWS.md.
      precommit: precommit_static ++ ["test.changed", "ast.check"],
      "precommit.full": precommit_static ++ ["test", "ast.check"]
    ]
  end

  # `mix test` on the files scripts/changed-tests.exs selects. Nothing selected is
  # not a failure: the change touches nothing a test can be mapped to, and CI runs
  # the suite.
  defp test_changed(args) do
    {files, 0} = System.cmd("elixir", ["scripts/changed-tests.exs"])

    case String.split(files, "\n", trim: true) do
      [] ->
        Mix.shell().info(
          "test.changed: no test file is affected by this change; CI runs the suite"
        )

      selected ->
        Mix.shell().info("test.changed: #{length(selected)} test file(s)")
        Mix.Task.run("test", selected ++ args)
    end
  end
end
