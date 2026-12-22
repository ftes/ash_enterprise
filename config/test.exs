import Config
# `ScopedEnv` reads a test's own override first (`ScopedEnv.Test.put_env/3`), so a
# test that switches a setting can run async. Compiled in for the suite only.
config :scoped_env, process_overrides?: true

# The history seed's engine (`AshEnterprise.Showcase.History.HeldJobs`) is Oban's Basic
# engine until a process holds its jobs, so the suite runs on it and the seed's tests test
# the engine the seed runs on.
config :ash_enterprise, Oban,
  testing: :manual,
  engine: AshEnterprise.Showcase.History.HeldJobs

# The tap worker test drives the real parsing/landing path with an
# injected runner; only the pipeline registration is config. The
# deterministic calendar fixture is registered the same way as in dev.
config :ash_enterprise, AshEnterprise.Ingestion,
  pipelines: %{
    "test_pipeline" => %{"command" => "unused-in-tests", "external_system" => "postgres"},
    "calendar_dev" => %{"fixture" => true, "external_system" => "calendar"}
  }

# The Nango edge never reaches the network in tests: every proxied request is
# answered by a `Req.Test` stub named after the proxy module. A test that does
# not stub it gets a loud `Req.Test` ownership error, not a real request.
config :ash_enterprise, AshEnterprise.Integration.Nango,
  base_url: "http://nango.test",
  req_options: [plug: {Req.Test, AshEnterprise.Integration.Nango.Proxy}],
  base_backoff_ms: 1,
  max_retry_delay_ms: 5_000

# The audit export (AshEnterprise.Audit.ExportWorker) has no endpoint in tests, so a cron
# run exports nothing. A test that passes one is answered by this `Req.Test` stub.
config :ash_enterprise, AshEnterprise.Audit.ExportWorker,
  req_options: [plug: {Req.Test, AshEnterprise.Audit.OtlpExport.Client}]

config :ash_enterprise, token_signing_secret: "2W7xIBrAeWb/GPoe4MBvPxA6NFwqqjl0"

# The suite registers its users through `:register_with_password`, the way a developer does
# (`AshEnterprise.Accounts.Changes.RefuseSelfRegistration`); a test that needs registration
# refused turns this off.
config :ash_enterprise, self_registration?: true

# The suite seeds its tenants without naming a password, so they get the fixed one
# (`AshEnterprise.Platform.Seeder.default_password!/0`); a test of the refusal turns this off.
config :ash_enterprise, fixed_seed_password?: true

# The browser tier walks each journey once more in this locale, which has no catalog: every
# message is its msgid accented, so a visible English word was never translated
# (`AshEnterpriseWeb.Locale.pseudo/0`, `test/e2e/journeys`).
config :ash_enterprise, pseudo_locale: "en_XA"

# The OIDC strategy is declared under test (ADR 0071), against a provider that is never
# called: the tests drive the sign-in action with what a provider would assert.
config :ash_enterprise, oidc_sign_in?: true

config :ash_enterprise, :oidc,
  base_url: "https://idp.example.test",
  client_id: "ash-enterprise-test",
  client_secret: "not-a-secret",
  redirect_uri: "http://localhost:4002/auth/user/oidc/callback"

# A fresh crypto-shredding master key every run (ADR 0024). Nothing sealed in
# a test outlives the sandbox transaction, so nothing needs a stable key.
config :ash_enterprise, AshEnterprise.Erasure,
  master_key: Base.encode64(:crypto.strong_rand_bytes(32))

config :bcrypt_elixir, log_rounds: 1

# Day boundaries and printed times in UTC, so time-of-day assertions do not
# depend on the deployment's display zone (`AshEnterprise.Platform.LocalTime`).
config :ash_enterprise, :display_time_zone, "Etc/UTC"

# ADR 0051: projections do not record business events in tests by default.
# The ledger's region lock is transaction-scoped, and a sandboxed test's
# transaction lasts the whole test, so every async test that projects a row
# would serialize on one lock. The tests that exercise the ledger are
# `async: false` and switch it on.
config :ash_enterprise, AshEnterprise.BusinessEvents, emit?: false, region: :test

# The lineage store keeps nothing in tests by default: most tests write rows
# and none of them is about lineage. The lineage tests are `async: false` and
# switch it to `:inline`, which writes inside their own sandbox transaction.
config :ash_enterprise, AshEnterprise.Lineage.Store, mode: :off
config :ash, policies: [show_policy_breakdowns?: true], disable_async?: true

# The drain ingests inside its own transaction, and the event appends ride it
# (a finding's evaluation can never reference a projection that did not
# commit). The event log's notifier hooks then fire after_transaction inside
# that still-open transaction — by design here, noise to Ash. The sandbox
# warning adds nothing to a suite that asserts on the committed outcome.
config :ash, warn_on_transaction_hooks?: false

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
# See config/dev.exs for why host and port are read from the environment.
#
# Each of the two repos below opens TEST_POOL_SIZE connections, twice the scheduler count when it
# is unset (what CI uses). Lanes sharing one host share the cluster's max_connections, and one
# suite at the default held 97 of 200, so set it on a shared host (the ship-a-change skill).
test_pool_size =
  case System.get_env("TEST_POOL_SIZE", "") do
    "" -> System.schedulers_online() * 2
    size -> String.to_integer(size)
  end

config :ash_enterprise, AshEnterprise.Repo,
  username: System.get_env("DB_USER", "postgres"),
  password: System.get_env("DB_PASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  database: "ash_enterprise_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: test_pool_size

# The evidence substrate's repo rides the SAME test database (the adjudication
# orchestrator joins its packets to the host's ledger rows in one sandbox), so
# the sandbox below is switched for both. Credentials mirror the host repo's;
# `priv` stays the package's own migration set (config.exs).
config :ash_evidence, AshEvidence.Repo,
  username: System.get_env("DB_USER", "postgres"),
  password: System.get_env("DB_PASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  database: "ash_enterprise_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: test_pool_size

# The hosted-schema knobs, mirroring config/dev.exs: when this application runs
# inside somebody else's database (ASH_SCHEMA set), that database may install
# its extensions in a non-public schema, so an unqualified `citext` (what every
# `:ci_string` attribute compiles to) cannot resolve without the search path
# below. Env-gated exactly like dev: unset, the test environment keeps the
# upstream behaviour and runs against a blank database.
ash_schema = System.get_env("ASH_SCHEMA")

if ash_schema do
  search_path =
    [ash_schema, "public", System.get_env("PG_EXTENSION_SCHEMA")]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.join(",")

  config :ash_enterprise, AshEnterprise.Repo,
    migration_default_prefix: ash_schema,
    parameters: [search_path: search_path]

  config :ash_evidence, AshEvidence.Repo,
    migration_default_prefix: ash_schema,
    parameters: [search_path: search_path]

  config :ash_enterprise, Oban, prefix: ash_schema
end

# We don't run a server during test. If one is required,
# you can enable the server option below.
# Salts for test only. Production reads both from the environment and refuses to
# boot without them (`AshEnterprise.Security.SigningSalts`, config/runtime.exs).
config :ash_enterprise,
  session_signing_salt: "test-session-salt-not-for-production-use"

config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  live_view: [signing_salt: "test-live-view-salt-not-for-production"]

# The endpoint serves only for the browser tier, which `mix test.browser` runs
# with E2E=1 and a free port in E2E_PORT. Every other `mix test` keeps
# `server: false`, so the rest of the suite is unaffected by this tier existing.
config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("E2E_PORT", "4002"))],
  secret_key_base: "n4HgSJ7vmCW06IRSD6hjs4qCWeiiG8tRpmubymXCcI+b5ytnOVjnk3ZNndtaJYJK",
  server: System.get_env("E2E") == "1"

# A browser's requests join the test's own sandbox through its user agent
# (`AshBrowserTests.SandboxHook`). Test only, so no other build carries it.
config :ash_enterprise, :sql_sandbox, true

# Chromium comes from the environment, never a Playwright download: devenv's
# `pkgs.chromium` by default, `E2E_CHROMIUM=<path>` for another binary, or
# `E2E_CHROMIUM=bundled` for the one Playwright installed for its driver, which
# is what CI uses — the runner image's own Chromium changes with every release.
e2e_chromium =
  case System.get_env("E2E_CHROMIUM") do
    "bundled" -> nil
    nil -> System.find_executable("chromium")
    path -> path
  end

config :phoenix_test,
  otp_app: :ash_enterprise,
  endpoint: AshEnterpriseWeb.Endpoint,
  playwright: [
    browser_pool: :chromium_pool,
    browser_pools: [
      [id: :chromium_pool, browser: :chromium, size: 2] ++
        if(e2e_chromium, do: [executable_path: e2e_chromium], else: [])
    ],
    # A module holds its browser from setup_all to its last test, so a module
    # can queue behind every other module. The bound is the whole tier's run
    # rather than one module's.
    browser_pool_checkout_timeout: 10 * 60_000,
    assets_dir: "./assets",
    timeout: 30_000,
    browser_launch_timeout: 90_000,
    # Both halves of each pair. `screenshot_dir` without `screenshot: true`
    # writes nothing at all, which is an easy way to upload an empty directory
    # for months without noticing.
    screenshot: true,
    screenshot_dir: "tmp/playwright/screenshots",
    trace: System.get_env("PW_TRACE") == "1",
    trace_dir: "tmp/playwright/traces"
  ]

# In test we don't send emails
config :ash_enterprise, AshEnterprise.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# The strangler notification bridge is off in tests. `LISTEN` is session state
# and needs a connection outside the pool, which `Ecto.Adapters.SQL.Sandbox` does
# not provide; and a bridge that fires on committed writes has nothing to say in
# a suite where every test rolls back. Tests that need the behaviour drive
# `AshStrangler.Listener.notify/2` directly.
config :ash_enterprise, :legacy_listener?, false

# The trace sink runs in tests: the design (docs/research/trace-storage-dev-to-prod.md
# §5) makes the ring the test-time assertion substrate, so the suite exercises the
# same capture path the dev loop reads. Spans flow through TraceSink.Processor
# — synchronous export, so a read immediately after an action sees its spans.
# Bounds are the code defaults; tests shrink them live via :trace_sink config.
config :opentelemetry,
  processors: [
    {AshEnterprise.Telemetry.SpanProcessor, %{}},
    {AshEnterprise.Telemetry.TraceSink.Processor, %{}}
  ]

config :ash_enterprise_telemetry, :trace_sink?, true

# The trigger index reads the database at boot, outside any test's checked-out connection,
# which the Ecto SQL sandbox refuses. See `AshEnterprise.Application.trigger_index/0`.
config :ash_enterprise, trigger_index?: false

# The process engine's advance jobs run synchronously, so a test can assert on where a process
# ended up rather than on the fact that a job was enqueued. Timers are still stored rather than
# fired -- `AshBpmn.Runtime.Oban.TestJobs.fire!/2` fires them explicitly, which is what makes an
# escalation test deterministic instead of a sleep.
config :ash_bpmn, oban_testing: :inline

# The engine runs inline here, so an operated run's finish finds its process tasks at once
# and never waits for them (`AshEnterprise.Journeys.OperatedRun.settle_ms/0`). A finish whose
# task never comes waits this long before it fails; the tests of the wait set their own.
config :ash_enterprise, :operated_run_settle_ms, 250

# The projector engine runs no servers in tests. A `Server` drains on its own
# connection outside any test's sandbox transaction, so async findings would be
# invisible (or fatal) to the test that caused them; the compliance tests drive
# `AshCompliance.Testing.drain_sync/2` instead — the same handler, grain and ops
# path, folded inside the caller's transaction. Leader monitors, the PubSub
# listener and the lag probe are all off with the servers.
config :ash_events_projections, start_projectors?: false, start_probe?: false

# The declared subject resources whose registry questions are queryable
# predicates of the facts surface (S1-65): the filter proposal mechanism
# derives its vocabulary from THESE declarations — host configuration,
# never discovery (the same posture as `config :ash_judgments, :ledger`).
# The test-support subjects are the only ones declaring questions today.
config :ash_enterprise, :system_one_subject_resources, [
  AshEnterprise.SystemOne.TestSupport.Note,
  AshEnterprise.SystemOne.TestSupport.Standard,
  AshEnterprise.SystemOne.ShowcaseSubject
]

# The boot-time privilege sync (AshEnterprise.Platform.PrivilegeSync) writes
# outside any test's sandbox; each test seeds the privileges it needs instead.
config :ash_enterprise, privilege_sync?: false

# SYNTHETIC feature flags for the flag tests (ADR 0072); no code path checks them.
config :ash_enterprise, AshEnterprise.Flags.Catalogue,
  flags: %{
    "ont_model_map" => "The model map at /app/ontology, which tests turn on (ADR 0081).",
    "ont_why" => "The Why page and explain's value form, which tests turn on (ADR 0078).",
    "ont_steward_why" => "The steward's Why links, which tests turn on (ADR 0078).",
    "ont_explore" => "Explore at /app/explore, which tests turn on.",
    "ont_record_page" => "The record page at /app/r, which tests turn on.",
    "ont_proposals" => "The proposals on /app/approvals, which tests turn on.",
    "ont_missions" => "The missions at /app/missions, which tests turn on.",
    "test.alpha" => "A synthetic flag the flag tests turn on and off.",
    "test.beta" => "A second synthetic flag, for isolation between keys."
  }

# The registry is built with two extensions, so the whole suite runs with the extension
# points in use (`AshEnterprise.Surfaces.Extension`, ADR 0088). Their surfaces open only for a
# person the tests mark as a field lead, or for nobody.
config :ash_enterprise, :surface_extensions, [
  AshEnterprise.Test.FieldExtension,
  AshEnterprise.Test.FaultyExtension
]

# MDM proposals: tests stub the LLM MFA per test; no default model runs.
config :ash_enterprise, :mdm_proposal_llm, nil

# Fault points (`AshEnterprise.Faults.point/1`) are compiled in here, and by the showcase's
# demo flag; everywhere else they compile to `:ok` and cannot be armed.
config :ash_enterprise, AshEnterprise.Faults, enabled?: true

# The showcase tour's fault panel is on, so its LiveView tests drive it; a test turns it off
# to see it go.
config :ash_enterprise, AshEnterprise.Showcase, fault_controls?: true

# Each test's audit-chain lock is its own (`AshEvents.Chain.LockKeyGenerator`, "Tests in a
# database sandbox"). A sandboxed test holds the lock it takes until it ends, and every tenant a
# test seeds writes to the one chain with no tenant, so without this async tests wait on each
# other, one at a time. The durability tier commits for real and turns it off below. The
# browser tier keeps the shared lock too: its trace assertions lose spans when every
# browser test really runs at once.
config :ash_events_chain, scope_locks_to_test_case?: System.get_env("E2E") != "1"

# The durability tier (`mix test.durability`, see docs/DURABILITY-TESTS.md). Its tests need
# what the SQL sandbox takes away: commits other connections can see, and a real Oban
# instance running jobs in its own processes. So the whole run switches over: no sandbox pool,
# a database of its own that the harness creates and drops, and Oban executing jobs. The
# ordinary suite never runs in this mode, and this mode runs nothing but `:durability` tests.
if System.get_env("ASH_ENTERPRISE_DURABILITY") in ["1", "true"] do
  durability_database = "ash_enterprise_test#{System.get_env("MIX_TEST_PARTITION")}_durability"

  config :ash_enterprise, :durability?, true

  # Its races and lock-order tests need the real chain lock, shared between processes.
  config :ash_events_chain, scope_locks_to_test_case?: false

  # Small pools: enough for a race to really overlap, few enough that a durability run beside
  # other checkouts' suites does not exhaust a shared cluster.
  config :ash_enterprise, AshEnterprise.Repo,
    database: durability_database,
    pool: DBConnection.ConnectionPool,
    pool_size: 10,
    force_drop: true

  config :ash_evidence, AshEvidence.Repo,
    database: durability_database,
    pool: DBConnection.ConnectionPool,
    pool_size: 2,
    force_drop: true

  # A real Oban: queues run, jobs execute in their own processes and retry, and this node leads
  # (only the leader stages retries and scheduled jobs; it is the only node on its database).
  #
  # The application's crontab is emptied, so no sweep acts on the tests' rows on its own
  # schedule; a test that needs a sweep runs it. AshOban still adds the entries for resource
  # triggers that declare a scheduler. The inherited Lifeline and Pruner stay: they act after
  # minutes and days, and AshOban treats an Oban with no plugins as one that never leads.
  #
  # The `planning` queue starts paused. Asking for a run enqueues its solve, and the tests here
  # drive a run by hand, so a worker would be a second one at the same run. A test that wants
  # the queue resumes it.
  config :ash_enterprise, Oban,
    testing: :disabled,
    plugins: [{Oban.Plugins.Cron, crontab: []}],
    peer: {Oban.Peers.Isolated, [leader?: true]},
    queues: [durability: 5, induction: 2, planning: [limit: 3, paused: true]]
end

# FEEL expression compile budget: the 250ms default flakes on loaded machines
# (trivial weekday rules blow it under parallel suite scheduling; AshEnterprise
# #70 evidence). 1000ms keeps the pathological-expression guard meaningful.
config :ash_decisions, :feel_timeout_ms, 5000

# Event replay may clear the resources it rebuilds here, as in dev
# (`AshEnterprise.Audit.ClearRecordsForReplay`; production leaves `allow?` false).
config :ash_enterprise, AshEnterprise.Audit.ClearRecordsForReplay,
  allow?: true,
  resources: [AshEnterprise.Accounts.BusinessUnit]

# Keyset cursors are signed, so a cursor a client wrote is refused (ADR 0073). A deployment
# derives its own from SECRET_KEY_BASE in config/runtime.exs.
config :ash, keyset_signing_secret: "test-only keyset signing secret, not a deployment value"

# The fixture documents the kernel's `mix paper.impact --layout <module>` compares a
# layout change against (test/support; run it as `MIX_ENV=test mix paper.impact`).
config :ash_paper, :impact_samples, AshEnterprise.Test.PaperSamples

# The host's kinds plus the synthetic ones the generic paper tests issue
# (test/support/paper_kind): the paper machinery is tested on a kind that is
# nobody's business data.
config :ash_enterprise, AshEnterprise.Documents.Paper,
  kinds: [
    AshEnterprise.Credentialing.Paper.CredentialStatusLetter,
    AshEnterprise.Test.Paper.ActivitySummary,
    AshEnterprise.Test.Paper.ActivitySummaryBrief
  ]

# The boot-time orphan sweeps read their LOCAL registries through a task
# outside the SQL sandbox's ownership, racing the first tests that start the
# app — a flake, not a fixture (the sweeps exist for the real instance, and
# the agents test calls its sweep directly).
config :ash_enterprise, :agents, sweep_orphans_on_boot?: false
config :ash_enterprise, :planning, sweep_orphans_on_boot?: false

# The random audit of the match band table draws by candidate id, which differs
# on every run: tests that are not about it draw nothing, and the audit tests set
# their own rate (`AshEnterprise.Mdm.Audit`).
config :ash_enterprise, AshEnterprise.Mdm.Audit, per_10_000: [admit: 0, omit: 0]

# Nor does any row go looking under the blocking keys on trial; the tests that
# want one set the rate (`AshEnterprise.Mdm.ShadowKeys`).
config :ash_enterprise, AshEnterprise.Mdm.ShadowKeys, per_10_000: 0
