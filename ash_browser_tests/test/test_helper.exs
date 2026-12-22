# Each invocation of this suite is a run of its own: the suite runs its fixture
# journeys more than once on purpose, and a run id shared with an earlier
# invocation would count those as retries.
if System.get_env("JOURNEYS_RUN_ID") in [nil, ""],
  do: System.put_env("JOURNEYS_RUN_ID", "package-#{System.pid()}")

alias AshBrowserTests.Fixture.Endpoint
alias AshBrowserTests.Fixture.GadgetMigration
alias AshBrowserTests.Fixture.GizmoMigration
alias AshBrowserTests.Fixture.Migration
alias AshBrowserTests.Fixture.Repo

config = Application.fetch_env!(:ash_browser_tests, Repo)

{:ok, _} = Application.ensure_all_started(:postgrex)
{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:ash_postgres)

_ =
  case Repo.__adapter__().storage_up(config) do
    :ok -> :ok
    {:error, :already_up} -> :ok
    {:error, reason} -> raise "could not create the test database: #{inspect(reason)}"
  end

{:ok, _} = Repo.start_link(pool: DBConnection.ConnectionPool, pool_size: 2)

Ecto.Migrator.run(Repo, [{1, Migration}, {2, GadgetMigration}, {3, GizmoMigration}], :up,
  all: true,
  log: false
)

:ok = GenServer.stop(Repo)

{:ok, _} = Repo.start_link()

endpoint_config = Application.fetch_env!(:ash_browser_tests, Endpoint)
port = AshBrowserTests.free_port()

Application.put_env(
  :ash_browser_tests,
  Endpoint,
  Keyword.merge(endpoint_config,
    http: [ip: {127, 0, 0, 1}, port: port],
    url: [host: "127.0.0.1", port: port]
  )
)

{:ok, _} =
  Phoenix.PubSub.Supervisor.start_link(
    name: AshBrowserTests.Fixture.PubSub,
    adapter: Phoenix.PubSub.PG2
  )

{:ok, _} = Endpoint.start_link()

# The second app the multi-app journeys walk, on a port of its own.
:ok = AshBrowserTests.Fixture.SecondApp.start!()

# The single-page app the navigation and session journeys walk, on a port of its own.
:ok = AshBrowserTests.Fixture.SpaApp.start!()

{:ok, _} =
  Oban.start_link(
    name: Oban,
    repo: Repo,
    testing: :manual,
    engine: AshEnterprise.Telemetry.ObanEngine,
    queues: false,
    plugins: false
  )

AshEnterprise.Telemetry.setup(
  otp_app: :ash_browser_tests,
  repo_prefixes: [[:ash_browser_tests, :fixture, :repo]],
  browser_context: true,
  db_statement: :enabled
)

AshBrowserTests.start!(endpoint: Endpoint)

Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

ExUnit.start(capture_log: true, exclude: [:live_backends])
