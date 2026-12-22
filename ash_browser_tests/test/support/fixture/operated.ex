defmodule AshBrowserTests.Fixture.OperatedServer do
  @moduledoc false
  # The fixture application as a deployment of its own, for operated mode: a
  # separate OS process (a peer node), its own database and port, reached only by
  # its base URL. It signs people in through a form, and begins and finishes runs
  # over a small JSON API behind a key, as a deployment someone operates would.

  require Logger

  alias AshBrowserTests.Fixture.Endpoint
  alias AshBrowserTests.Fixture.GadgetMigration
  alias AshBrowserTests.Fixture.GizmoMigration
  alias AshBrowserTests.Fixture.Migration
  alias AshBrowserTests.Fixture.Repo

  # The configuration the peer needs from this VM.
  @apps [:ash_browser_tests, :phoenix, :ash, :ash_enterprise_telemetry, :opentelemetry]

  @doc """
  Starts the deployment and returns `{peer, base_url}`. `accounts` are the
  people who may sign in (`%{user => password}`), and `key` the API key that
  begins and finishes runs.
  """
  def start!(accounts, key) do
    port = AshBrowserTests.free_port()
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: paths})
    env = for app <- @apps, do: {app, Application.get_all_env(app)}
    :ok = :peer.call(peer, Application, :put_all_env, [env])
    :ok = :peer.call(peer, __MODULE__, :serve, [port, accounts, key], 120_000)
    {peer, "http://127.0.0.1:#{port}"}
  end

  @doc false
  # Runs on the peer.
  def serve(port, accounts, key) do
    Logger.configure(level: :warning)

    {:ok, _apps} =
      Application.ensure_all_started([
        :ecto_sql,
        :ash_postgres,
        :phoenix,
        :bandit,
        :req,
        :ash_enterprise_telemetry
      ])

    config =
      :ash_browser_tests
      |> Application.fetch_env!(Repo)
      |> Keyword.merge(pool: DBConnection.ConnectionPool, pool_size: 4)
      |> Keyword.update!(:database, &(&1 <> "_operated"))

    Application.put_env(:ash_browser_tests, Repo, config)
    Application.put_env(:ash_browser_tests, :operated_accounts, accounts)
    Application.put_env(:ash_browser_tests, :operated_key, key)

    Application.put_env(
      :ash_browser_tests,
      Endpoint,
      Keyword.merge(Application.fetch_env!(:ash_browser_tests, Endpoint),
        http: [ip: {127, 0, 0, 1}, port: port],
        url: [host: "127.0.0.1", port: port],
        server: true
      )
    )

    _ =
      case Repo.__adapter__().storage_up(config) do
        :ok -> :ok
        {:error, :already_up} -> :ok
      end

    children = [
      Repo,
      {Phoenix.PubSub, name: AshBrowserTests.Fixture.PubSub},
      AshBrowserTests.Fixture.OperatedRuns,
      Endpoint
    ]

    {:ok, supervisor} = Supervisor.start_link(children, strategy: :one_for_one)
    Process.unlink(supervisor)

    Ecto.Migrator.run(Repo, [{1, Migration}, {2, GadgetMigration}, {3, GizmoMigration}], :up,
      all: true,
      log: false
    )

    AshEnterprise.Telemetry.setup(
      otp_app: :ash_browser_tests,
      repo_prefixes: [[:ash_browser_tests, :fixture, :repo]],
      browser_context: true,
      db_statement: :enabled
    )

    :ok
  end

  @doc false
  # Runs on the peer: the widget `id` as the deployment holds it.
  def widget(id), do: Ash.get!(AshBrowserTests.Fixture.Widget, id, authorize?: false)
end

defmodule AshBrowserTests.Fixture.OperatedRuns do
  @moduledoc false
  # The runs the operated deployment began, by token.
  use Agent

  def start_link(_opts), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  def begin(token, run), do: Agent.update(__MODULE__, &Map.put(&1, token, run))

  def finish(token, manifest) do
    Agent.get_and_update(__MODULE__, fn runs ->
      case runs[token] do
        nil -> {{:error, 404}, runs}
        %{manifest: nil} = run -> {:ok, Map.put(runs, token, %{run | manifest: manifest})}
        _finished -> {{:error, 409}, runs}
      end
    end)
  end
end

defmodule AshBrowserTests.Fixture.OperatedController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html, :json]

  alias AshBrowserTests.Fixture.OperatedRuns
  alias AshBrowserTests.Fixture.Widget

  def sign_in_form(conn, _params) do
    html(conn, """
    <form method="post" action="/sign-in">
      <input type="hidden" name="_csrf_token" value="#{Plug.CSRFProtection.get_csrf_token()}" />
      <label for="user">User</label>
      <input id="user" name="user" type="text" />
      <label for="password">Password</label>
      <input id="password" name="password" type="password" />
      <button type="submit">Sign in</button>
    </form>
    """)
  end

  def sign_in(conn, %{"user" => user, "password" => password}) do
    accounts = Application.get_env(:ash_browser_tests, :operated_accounts, %{})

    if is_binary(accounts[user]) and Plug.Crypto.secure_compare(accounts[user], password) do
      conn |> put_session("user", user) |> redirect(to: "/whoami")
    else
      conn |> put_status(403) |> html(~s(<p id="refused">Not signed in.</p>))
    end
  end

  def begin(conn, %{"journey" => journey, "locale" => locale}) do
    with :ok <- authorized(conn) do
      widget =
        Widget
        |> Ash.Changeset.for_create(:create, %{name: "Operated sprocket"})
        |> Ash.create!(authorize?: false)

      token = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
      OperatedRuns.begin(token, %{journey: journey, locale: locale, manifest: nil})
      json(conn, %{"token" => token, "bindings" => %{"widget" => %{"id" => widget.id}}})
    end
  end

  def finish(conn, %{"token" => token, "manifest" => manifest}) do
    with :ok <- authorized(conn) do
      case OperatedRuns.finish(token, manifest) do
        :ok -> json(conn, %{"recorded" => "run #{token}, #{manifest["status"]}"})
        {:error, status} -> conn |> put_status(status) |> json(%{"error" => "refused"})
      end
    end
  end

  defp authorized(conn) do
    key = Application.get_env(:ash_browser_tests, :operated_key)

    case get_req_header(conn, "authorization") do
      ["Bearer " <> given] when is_binary(key) ->
        if Plug.Crypto.secure_compare(given, key), do: :ok, else: refuse(conn)

      _other ->
        refuse(conn)
    end
  end

  defp refuse(conn), do: conn |> put_status(403) |> json(%{"error" => "refused"})
end

defmodule AshBrowserTests.Fixture.OperatedHost do
  @moduledoc false
  # The fixture's host in operated mode: the journey host's surfaces, a sign-in
  # through the deployment's form, and runs begun and finished over its API. It
  # tells the test what each operated callback was asked.
  @behaviour AshBrowserTests.Journeys.Host

  import Fluffy, only: [visit: 2]

  alias AshBrowserTests.Fixture.JourneyHost
  alias AshJourneys.Manifest

  @impl true
  defdelegate path(surface, bindings), to: JourneyHost

  @impl true
  defdelegate manifest_opts(locale), to: JourneyHost

  @impl true
  def sign_in(_conn, _actor, _context), do: raise("an operated run signs in through the form")

  @impl true
  def operated_begin(begun, credentials, context) do
    send(self(), {:operated_begin, begun, context})

    case api(context, "/operated/begin", credentials, %{
           journey: begun.journey,
           locale: begun.locale
         }) do
      {:ok, %{"token" => token, "bindings" => bindings}} ->
        bindings =
          Map.new(bindings, fn {name, %{"id" => id}} ->
            {String.to_existing_atom(name), %{id: id}}
          end)

        send(self(), {:operated_bound, bindings})
        {:ok, %{token: token, bindings: bindings}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def operated_sign_in(conn, %{name: name}, credentials, _context) do
    %{"user" => user, "password" => password} = credentials["personas"][Atom.to_string(name)]

    conn
    |> visit("/sign-in")
    |> Fluffy.fill(Fluffy.Locator.by_label("User", exact: true), user)
    |> Fluffy.fill(Fluffy.Locator.by_label("Password", exact: true), password)
    |> Fluffy.click(Fluffy.Locator.Roles.button("Sign in", exact: true))
    |> Fluffy.Assert.assert_has(
      Fluffy.Locator.by_css("#whoami")
      |> Fluffy.Locator.filter(has_text: user)
    )
  end

  @impl true
  def operated_finish(token, manifest, credentials, context) do
    send(self(), {:operated_finish, token, manifest})

    case api(context, "/operated/finish", credentials, %{
           token: token,
           manifest: Manifest.to_json(manifest)
         }) do
      {:ok, %{"recorded" => recorded}} -> {:ok, recorded}
      {:error, reason} -> {:error, reason}
    end
  end

  defp api(context, path, credentials, body) do
    case Req.post(context.base_url <> path,
           json: body,
           auth: {:bearer, credentials["key"]},
           retry: false
         ) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status}} -> {:error, "#{path} answered #{status}"}
      {:error, exception} -> {:error, Exception.message(exception)}
    end
  end
end
