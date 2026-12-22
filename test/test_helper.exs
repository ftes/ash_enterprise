e2e? = System.get_env("E2E") == "1"

# The table behind `ScopedEnv.Test`'s per-test overrides; this process owns it for the run.
ScopedEnv.Test.start!()

# `AshBrowserTests.Reporter` records each test's outcome so
# `mix ash_browser_tests.report` can join it to the screenshot and trace that
# test left behind — those filenames carry no outcome of their own. Only for the
# browser tier: a plain `mix test` has no media for it to describe, and would
# leave a stale results file for the report task to believe.
if e2e? do
  ExUnit.start(formatters: [ExUnit.CLIFormatter, AshBrowserTests.Reporter])
else
  ExUnit.start()
end

# A LiveView's patch or a process's reply reaches the test as a message, and with async files
# sharing the cores it can take longer than ExUnit's default 100 ms to arrive. Waiting up to a
# second changes no outcome: `assert_receive`/`assert_patch` still fail if it never comes, and
# `refute_receive` keeps its own timeout. Not the browser tier: its waits are its own.
unless e2e?, do: ExUnit.configure(assert_receive_timeout: 1_000)

# `AshEnterprise.TestTimings` records the files a run ran and their seconds, for CI's balanced
# shards (scripts/ci-shard.exs). Only when TEST_TIMINGS_OUT names the file to write.
if System.get_env("TEST_TIMINGS_OUT") do
  ExUnit.configure(formatters: ExUnit.configuration()[:formatters] ++ [AshEnterprise.TestTimings])
end

AshEnterprise.Test.FootprintGate.start()

if AshEnterprise.Durability.enabled?() do
  # The durability tier: no sandbox, a dedicated database, a real Oban. It runs only the
  # `:durability` tests and drops its database when the suite ends. See
  # docs/DURABILITY-TESTS.md.
  AshEnterprise.Durability.configure_suite!()
else
  # `:instrument_contract` runs only under `mix test --only instrument_contract`
  # (the dual contract test needs a reachable instrument); include wins over
  # exclude in ExUnit, so the --only flag still selects it. Same posture as
  # ash_judgments' own helper.
  # `:in_zone_live` asks the real in-zone runtime (synthetic data only); run it
  # with `--only in_zone_live` and S1_GEN_BASE_URL / S1_GEN_MODEL set.
  # `:durability` runs only under `mix test.durability`, which switches the
  # whole run off the sandbox (docs/DURABILITY-TESTS.md).
  # `:backup_drill` dumps and restores the test database, which needs pg_dump no older than
  # the server; CI runs it in the `integration` job with `mix test --only backup_drill`.
  # `:scale` seeds 50,000 rows to hold the page budget; CI runs it in the `integration` job
  # with `mix test --only scale` (test/ash_enterprise/scale/).
  # `:integration` is the real MiniZinc backend (test/ash_enterprise/planning/integration), which
  # shells out to `minizinc` under `prlimit`; CI runs it in the `integration` job with
  # `mix test --only integration test/ash_enterprise/planning/integration`.
  # `:e2e` is the browser tier (test/e2e), which needs a served endpoint and a
  # Chromium. Excluded unless `mix test.browser` asked for it, so `mix test`
  # stays what it was.
  # Quarantined flaky tests (test/flaky_tests.tsv, docs/FLAKY-TESTS.md): CI listed them after
  # they failed and then passed on a rerun. Excluded from every run; the nightly flaky job
  # runs them in their files with `--include test:<name>`, which wins over this.
  flaky =
    for line <- String.split(File.read!("test/flaky_tests.tsv"), "\n"),
        not String.starts_with?(line, "#"),
        [_file, name | _] <- [String.split(line, "\t")],
        do: {:test, name}

  ExUnit.configure(
    exclude:
      [:instrument_contract, :in_zone_live, :durability, :scale, :backup_drill, :integration] ++
        if(e2e?, do: [], else: [:e2e]) ++ flaky
  )

  Ecto.Adapters.SQL.Sandbox.mode(AshEnterprise.Repo, :manual)
  # The evidence substrate's repo rides the same test database (AST-152); its
  # sandbox follows the host's.
  Ecto.Adapters.SQL.Sandbox.mode(AshEvidence.Repo, :manual)

  # The privilege catalogue is global, and every tenant a test seeds upserts it
  # (`Seeder.seed_tenant/1` -> `seed_privileges/0`). Inside a sandbox each test's
  # upsert stays uncommitted until that test ends, so the next test to seed waits on
  # its row locks for as long as the first one runs: an async test, or a browser
  # test holding a page open, past the 15-second checkout deadline, which cancels
  # the statement (57014, #241). Committed once here, the catalogue is already whole
  # when a test seeds, and its `seed_privileges/0` only reads.
  Ecto.Adapters.SQL.Sandbox.unboxed_run(AshEnterprise.Repo, fn ->
    AshEnterprise.Platform.Seeder.seed_privileges()
  end)

  # Starts the Playwright supervisor, points PhoenixTest at the endpoint and
  # attaches the sandbox hook. Only for the tier that needs a browser.
  if e2e? do
    AshBrowserTests.start!(endpoint: AshEnterpriseWeb.Endpoint)
  end
end
