import Config
config :ash, policies: [show_policy_breakdowns?: true]

# --- Dev-loop trace sink (docs/research/trace-storage-dev-to-prod.md §5) -------
#
# The sink is a consumer of the span pipeline, not a competing pipeline: spans
# flow through the ordinary SDK into `AshEnterprise.Telemetry.TraceSink` via
# the SIMPLE processor (the batch processor's default 5s scheduled_delay_ms
# would kill the sub-second read-after-write the dev loop needs — design §1).
#
# Setting OTEL_EXPORTER_OTLP_ENDPOINT (config/runtime.exs) adds the OTLP batch
# processor after the sink; both then receive every span.
config :opentelemetry,
  processors: [
    {AshEnterprise.Telemetry.SpanProcessor, %{}},
    {AshEnterprise.Telemetry.TraceSink.Processor, %{}}
  ]

# Ring bounds (defaults shown; override to shrink for experiments — tests
# shrink them live). See AshEnterprise.Telemetry.TraceSink.
config :ash_enterprise_telemetry, :trace_sink?, true
config :ash_enterprise_telemetry, :trace_sink, ring_size: 50, max_spans: 20_000

# Configure your database.
#
# Connection details come from the environment rather than being hardcoded,
# because devenv allocates the Postgres port dynamically -- it asks for 5432 but
# shifts if anything already holds it (a system Postgres, a Docker container,
# a second devenv project). PGHOST/PGPORT are exported by the devenv postgres
# service and are the only trustworthy source. The literals below are fallbacks
# for running outside devenv.
config :ash_enterprise, AshEnterprise.Repo,
  username: System.get_env("DB_USER", "postgres"),
  password: System.get_env("DB_PASSWORD", "postgres"),
  hostname: System.get_env("PGHOST_REMOTE", System.get_env("PGHOST", "localhost")),
  port: String.to_integer(System.get_env("PGPORT_REMOTE", System.get_env("PGPORT", "5432"))),
  database: System.get_env("DB_NAME", System.get_env("PGDATABASE", "ash_enterprise_dev")),
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

# The evidence substrate's repo rides the SAME dev database (the adjudication
# orchestrator joins its packets to the host's ledger rows), as it does in test
# and prod. Without this it has no credentials and every connect fails at boot.
config :ash_evidence, AshEvidence.Repo,
  username: System.get_env("DB_USER", "postgres"),
  password: System.get_env("DB_PASSWORD", "postgres"),
  hostname: System.get_env("PGHOST_REMOTE", System.get_env("PGHOST", "localhost")),
  port: String.to_integer(System.get_env("PGPORT_REMOTE", System.get_env("PGPORT", "5432"))),
  database: System.get_env("DB_NAME", System.get_env("PGDATABASE", "ash_enterprise_dev")),
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

# --- Hosting this application inside somebody else's database ------------------
#
# Upstream, `mix setup` owns its whole database: it creates `ash_enterprise_dev`,
# puts the simulated legacy estate in `legacy.*` and everything of its own in
# `public`. That is right for the reference app and wrong for the hosted POC,
# where the point is to run against the EXISTING legacy database --
# the one the legacy service's knex migrations own -- so ash_strangler has a
# real legacy schema to strangle rather than a simulated one.
#
# Sharing a database with another migration system is only safe if the two can
# never contend for a table, so this application takes a Postgres schema of its
# own and stays inside it. Three knobs, each defaulting to the upstream
# behaviour, so `mix setup` outside the private workspace is unchanged:
#
#   DB_NAME              which database to connect to. Unset, devenv's PGDATABASE,
#                        which carries the per-worktree suffix (devenv.nix).
#   ASH_SCHEMA           the schema this application OWNS. Every Ash migration
#                        runs in it and `schema_migrations` lives in it, so Ash's
#                        migration history and knex's `legacy.knex_migrations`
#                        are separate objects in separate schemas. Unset, tables
#                        land in `public` exactly as before.
#   PG_EXTENSION_SCHEMA  where the host database installed its extensions, if not
#                        `public`. The host's has citext and uuid-ossp in the
#                        legacy schema, and Ash's `:ci_string` attributes
#                        compile to an unqualified `citext` column type -- so
#                        without this on the search path, migrating fails with
#                        `type "citext" does not exist`.
#
# NOTE the ordering below: the owned schema is FIRST, so an unqualified name
# always resolves to this application's table before the host's. The trade is
# real and deliberate -- a table this application expects but has not created
# could resolve to a same-named legacy one (`users` exists on both sides) rather
# than erroring. Ash creates every table it reads, so that requires a migration
# to have been skipped; a later change removes the trade entirely by declaring `schema`
# on the resources instead of relying on a search path.
ash_schema = System.get_env("ASH_SCHEMA")

# ADR 0010: the development ingestion pipeline. `tap-postgres` reads
# this app's own dev database (deterministic, no external account needed) and
# lands `public.privileges` rows as immutable `Ingestion.SourceObject`s. The
# command lives here, never in job args — a job only names the pipeline.
config :ash_enterprise, AshEnterprise.Ingestion,
  pipelines: %{
    "app_db" => %{
      "command" =>
        "cd #{File.cwd!()}/tmp/ingestion/dogfood_tap && #{System.user_home!()}/ash_enterprise/.devenv/state/venv/bin/meltano invoke tap-postgres",
      "external_system" => "postgres"
    },
    # The deterministic calendar fixture — no OAuth, no external
    # account, byte-identical Singer output every run. TapWorker bypasses the
    # runner for fixture pipelines; Projection.replay(:calendar) turns the
    # landed rows into CalendarEvents.
    "calendar_dev" => %{"fixture" => true, "external_system" => "calendar"}
  }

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

  # Oban does NOT read Ecto's `migration_default_prefix`: `Oban.Migration.up/1`
  # and the supervisor both default to `prefix: "public"` independently. Set
  # here so the job tables follow the rest of this application's tables instead
  # of being the one thing left in `public`.
  config :ash_enterprise, Oban, prefix: ash_schema
end

# For development, we disable any cache and enable
# debugging and code reloading.
#
# The watchers configuration can be used to run external
# watchers to your application. For example, we can use it
# to bundle .js and .css sources.
# Salts for dev only. Production reads both from the environment and refuses to
# boot without them (`AshEnterprise.Security.SigningSalts`, config/runtime.exs).
config :ash_enterprise,
  session_signing_salt: "dev-session-salt-not-for-production-use"

config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  live_view: [signing_salt: "dev-live-view-salt-not-for-production"]

config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  # Binding to loopback ipv4 address prevents access from other machines.
  #
  # PHX_IP=0.0.0.0 is how the hosted POC opts out: the app runs inside a dev
  # container and the port is published from the workspace node, so a loopback
  # bind is unreachable from the thing doing the publishing and the declared
  # port in .sdlc/app.yaml would answer nothing. The default is unchanged.
  http: [
    ip:
      case System.get_env("PHX_IP") do
        nil -> {127, 0, 0, 1}
        addr -> addr |> String.to_charlist() |> :inet.parse_address() |> elem(1)
      end
  ],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "i7tqsl9XG9p5eOzO0WRHPYhfyw/9qsM5Ssp+ow05nxM4ivKRb4bS3XwAbHjTNrIs",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:ash_enterprise, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:ash_enterprise, ~w(--watch)]}
  ]

# ## SSL Support
#
# In order to use HTTPS in development, a self-signed
# certificate can be generated by running the following
# Mix task:
#
#     mix phx.gen.cert
#
# Run `mix help phx.gen.cert` for more information.
#
# The `http:` config above can be replaced with:
#
#     https: [
#       port: 4001,
#       cipher_suite: :strong,
#       keyfile: "priv/cert/selfsigned_key.pem",
#       certfile: "priv/cert/selfsigned.pem"
#     ],
#
# If desired, both `http:` and `https:` keys can be
# configured to run both http and https servers on
# different ports.

# The dev-only surfaces, on by default here: /admin (AshAdmin), /dev/dashboard and
# /dev/mailbox, /clarity, /canvas, the API explorers (/gql/playground, /api/json/swaggerui)
# and the in-app /ash_agent/mcp tools, plus the endpoint's Tidewave and /ash_ai/mcp, which evaluate
# code for a loopback caller. The router and the endpoint read this when they compile, so
# `DEV_ROUTES=false` (or 0) at COMPILE time builds the dev config without any of them, for an
# instance that runs this configuration but is shown to other people. Set it for every mix
# command that builds or runs that instance; Mix recompiles the router when it changes.
config :ash_enterprise,
  dev_routes: System.get_env("DEV_ROUTES") not in ~w(false 0),
  token_signing_secret: "qaZQqvCZKqxY3RCtI+Ofq4CLfBwXHI+r"

# A seed or demo run that names no password gives its people the fixed, public `password1234`
# (`AshEnterprise.Platform.Seeder.default_password!/0`). Only here and in test; anywhere else the
# seed tasks refuse and ask for `--password-file`. `FIXED_SEED_PASSWORD=false` refuses it on an
# instance that runs this configuration for other people (config/runtime.exs).
config :ash_enterprise, fixed_seed_password?: true

# Anyone may register at /register (`AshEnterprise.Accounts.Changes.RefuseSelfRegistration`).
# An instance running this configuration for other people turns it off with
# `SELF_REGISTRATION=false` (config/runtime.exs).
config :ash_enterprise, self_registration?: true

# Do not include metadata nor timestamps in development logs
config :logger, :default_formatter, format: "[$level] $message\n"

# Set a higher stacktrace during development. Avoid configuring such
# in production as building large stacktraces may be expensive.
config :phoenix, :stacktrace_depth, 20

# Initialize plugs at runtime for faster development compilation
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  # Include debug annotations and locations in rendered markup.
  # Changing this configuration will require mix clean and a full recompile.
  debug_heex_annotations: true,
  debug_attributes: true,
  # Enable helpful, but potentially expensive runtime checks
  enable_expensive_runtime_checks: true

# Disable swoosh api client as it is only required for production adapters.
config :swoosh, :api_client, false

# The showcase's fault panel (AshEnterprise.Showcase) and the fault points it arms.
config :ash_enterprise, AshEnterprise.Showcase, fault_controls?: true

# Event replay may clear the resources it rebuilds in development
# (`AshEnterprise.Audit.ClearRecordsForReplay`; production leaves `allow?` false). Name what a
# replay should rebuild; everything not named keeps its rows.
config :ash_enterprise, AshEnterprise.Audit.ClearRecordsForReplay,
  allow?: true,
  resources: [AshEnterprise.Accounts.BusinessUnit]

# Keyset cursors are signed, so a cursor a client wrote is refused (ADR 0073). A deployment
# derives its own from SECRET_KEY_BASE in config/runtime.exs, and so does a dev-config instance
# that sets SECRET_KEY_BASE (config/runtime.exs).
config :ash, keyset_signing_secret: "dev-only keyset signing secret, not a deployment value"

# The Playwright tier (`mix test.playwright`, test/playwright) runs in dev, against this server
# on E2E_PORT: what playwright.config.ts set, the base URL and a 10 s expect timeout, and a trace
# of each failed test under test-results/, which the e2e job uploads. Lit renders everything in
# open shadow roots; Playwright's engines pierce those natively.
config :playwright, :test,
  base_url: "http://127.0.0.1:#{System.get_env("E2E_PORT", "4100")}",
  expect: [timeout: 10_000],
  trace: :retain_on_failure
