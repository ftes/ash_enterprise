defmodule Mix.Tasks.AshEnterprise.Legacy.Setup do
  @shortdoc "Creates and seeds the simulated legacy schema"

  @moduledoc """
  Creates and seeds the simulated legacy schema in `legacy.*`.

      mix ash_enterprise.legacy.setup
      mix ash_enterprise.legacy.setup --schema-only
      mix ash_enterprise.legacy.setup --no-ledger

  Plain SQL applied with `psql`, **not** an Ecto migration and **not** an Ash
  resource. That is the point rather than an implementation detail: the whole
  exercise is about a schema this application does not own, and the moment
  `legacy.*` appears in `priv/repo/migrations` the demo is lying about the
  situation it demonstrates. See `priv/legacy/README.md`.

  `psql` rather than `AshEnterprise.Repo.query!/1` because the scripts are
  multi-statement and contain `DO $$ ... $$` blocks; Postgrex's extended
  protocol refuses more than one command per query, and splitting the files on
  semicolons would corrupt the dollar-quoted bodies. The connection settings are
  read from the repo's own config, so this still honours the dynamically
  allocated `PGPORT` (see `CLAUDE.md`).

  Idempotent. `schema.sql` uses `IF NOT EXISTS` throughout and `seed.sql`
  truncates before inserting, so re-running resets the legacy estate to its
  seeded state without accumulating rows.

  ## `--no-ledger`

  Once the migrations have run, `legacy.users` carries the change ledger's trigger, so seeding
  writes one `legacy_change_events` row per user. That is right for development and demo data:
  the drain picks the rows up and `projected_users` follows the reset. `--no-ledger` seeds with
  the trigger off, for a database whose ledger nothing drains. The `test` alias uses it: the seed
  commits before the suite starts, outside the sandbox, so every run would otherwise leave nine
  more events waiting.

  The trigger is switched off and on again in the transaction that seeds, so no other session's
  write goes unrecorded and a failed seed leaves the trigger as it was.
  """

  use Mix.Task

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} = OptionParser.parse!(argv, strict: [schema_only: :boolean, ledger: :boolean])

    apply_file("schema.sql")

    unless opts[:schema_only] do
      apply_file("seed.sql", ledger?: Keyword.get(opts, :ledger, true))
    end

    Mix.shell().info([:green, "legacy schema ready", :reset, " (schema `legacy`)"])
  end

  defp apply_file(name, opts \\ []) do
    path = Application.app_dir(:ash_enterprise, ["priv", "legacy", name])
    path = if File.exists?(path), do: path, else: Path.join(["priv", "legacy", name])

    Mix.shell().info("applying priv/legacy/#{name}")

    {output, status} =
      try do
        System.cmd("psql", psql_args() ++ file_args(path, opts),
          stderr_to_stdout: true,
          env: psql_env()
        )
      rescue
        ErlangError ->
          Mix.raise("""
          `psql` is not on PATH, so the simulated legacy schema cannot be applied.

          It is applied with psql rather than as a migration on purpose -- see
          priv/legacy/README.md -- so this is a missing dependency rather than
          something to work around. Inside devenv it is already present; a CI
          image needs the postgresql client package.
          """)
      end

    if status != 0 do
      Mix.raise("""
      psql failed applying priv/legacy/#{name} (exit #{status}):

      #{output}
      """)
    end
  end

  # `legacy.users` is the one relation with a ledger trigger. `USER` leaves the foreign keys'
  # own triggers on. The setup created the table, so its role owns it and may do this.
  defp file_args(path, opts) do
    if Keyword.get(opts, :ledger?, true) do
      ["--file", path]
    else
      [
        "--single-transaction",
        "--command",
        "ALTER TABLE legacy.users DISABLE TRIGGER USER",
        "--file",
        path,
        "--command",
        "ALTER TABLE legacy.users ENABLE TRIGGER USER"
      ]
    end
  end

  @doc false
  # Public only so `AshEnterprise.Legacy.SetupTaskTest` can assert the two
  # properties that turned a 44-second test suite into a 37-minute CI hang:
  # that psql can never prompt, and that the password is not on the command line.
  def psql_args do
    config = AshEnterprise.Repo.config()

    [
      "--host",
      to_string(config[:hostname] || "localhost"),
      "--port",
      to_string(config[:port] || 5432),
      "--username",
      to_string(config[:username] || "postgres"),
      "--dbname",
      to_string(Keyword.fetch!(config, :database)),
      # Fail on the first error rather than reporting success after a partial
      # apply, and keep the output to what actually matters.
      "--set",
      "ON_ERROR_STOP=1",
      "--quiet",
      "--no-psqlrc",
      # NEVER prompt. Without this, a server that wants a password -- which is
      # every CI postgres service, since they are started with POSTGRES_PASSWORD
      # -- makes psql read the password from the terminal, and `System.cmd/3`
      # gives it a terminal that will never answer. The task then hangs until the
      # job times out, with no output and nothing to read.
      #
      # This is not a hypothetical: it cost a 37-minute CI run that reported
      # nothing but "in progress". `--no-password` turns that into an immediate,
      # legible authentication error.
      "--no-password"
    ]
  end

  # `PGPASSWORD` from the repo's own config, so the credentials psql uses and the
  # credentials Ecto uses cannot drift. Nothing is passed on the command line:
  # arguments are visible in `ps` to every user on the machine.
  #
  # Omitted entirely when the config has no password, which is the local
  # `devenv` case -- its cluster trusts local connections, and setting an empty
  # PGPASSWORD there would be a password attempt rather than the absence of one.
  @doc false
  def psql_env do
    case AshEnterprise.Repo.config()[:password] do
      nil -> []
      "" -> []
      password -> [{"PGPASSWORD", to_string(password)}]
    end
  end
end
