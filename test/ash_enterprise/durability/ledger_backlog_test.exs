defmodule AshEnterprise.Durability.LedgerBacklogTest do
  @moduledoc """
  A backlog of legacy change events drains, and a test run does not build one up.

  `AshEnterprise.Ledger.UserDrainWorker` ingests a batch in one transaction, and the connection
  limit covers the whole transaction. A batch too large to commit inside it is rolled back and
  claimed again by the next attempt, for ever, which the sandbox's small ledgers never show. Here
  several hundred events wait and one real Oban job has to take them all.

  The seed half is here because it commits: the `test` alias seeds `legacy.*` with `psql`, outside
  any sandbox, on every run.

  Cleanup: each test's legacy users, ledger events and projections are removed in `on_exit`. The
  compliance and audit events stay, as they are append-only by design; the suite drops the whole
  database when it ends.
  """

  use AshEnterprise.DurabilityCase, async: false

  alias AshEnterprise.Ledger.UserDrainWorker
  alias AshEnterprise.Legacy.Estate

  # More than the 200 events a generated worker takes at once, and several times what fits in one
  # 15-second transaction when they are all in the same batch.
  @backlog 300

  setup_all do
    AshEnterprise.Platform.Seeder.seed_legacy_estate()
    # Ingestion records the KYC events too, and refuses without an active bundle.
    {:ok, _bundle} = AshEnterprise.Compliance.Seeds.seed(Estate.organization_id())
    :ok
  end

  setup do
    {:ok, _} = UserDrainWorker.drain()
    assert waiting() == 0

    login = "backlog-#{System.unique_integer([:positive])}"

    on_exit(fn ->
      clean_up!(login)
      {:ok, _} = UserDrainWorker.drain()
    end)

    %{login: login}
  end

  @tag timeout: 300_000
  test "one job drains several hundred waiting events, each of them once", %{login: login} do
    legacy_ids = insert_legacy_users!(login, @backlog)
    assert waiting() == @backlog
    [[last_review]] = rows("SELECT coalesce(max(id), 0) FROM compliance_events")

    subscribe_jobs()
    {:ok, %{id: job_id}} = UserDrainWorker.nudge(0)

    # The first outcome, not an eventual success: a retry that gets through would hide a batch
    # that did not.
    assert_receive {:oban_job, ^job_id, outcome, _meta}, 240_000
    assert outcome == :success

    assert waiting() == 0

    assert [[@backlog]] =
             rows("SELECT count(*) FROM projected_users WHERE legacy_id = ANY($1)", [legacy_ids])

    # Exactly once: an event ingested twice would have filed its reviews twice, under the same
    # correlation id and control. Only this drain's: a seed restarts `legacy.users`' ids, so an
    # earlier test's reviews, which are never removed, can name the same subjects.
    assert [[@backlog, 1]] =
             rows(
               """
               SELECT count(DISTINCT correlation_id), max(filed) FROM (
                 SELECT metadata->>'correlation_id' AS correlation_id, count(*) AS filed
                   FROM compliance_events
                  WHERE metadata->>'subject_id' = ANY($1) AND id > $2
                  GROUP BY metadata->>'correlation_id', metadata->>'control_id'
               ) AS reviews
               """,
               [Enum.map(legacy_ids, &to_string/1), last_review]
             )
  end

  test "an event that cannot be ingested leaves the batches before it drained", %{login: login} do
    insert_legacy_users!(login, 25)

    # An update with no row image.
    [[poison_id]] =
      rows("""
      INSERT INTO legacy_change_events (source_schema, source_table, operation, primary_key)
      VALUES ('legacy', 'users', 'update', '{"id": 999999999}')
      RETURNING id
      """)

    on_exit(fn -> Repo.query!("DELETE FROM legacy_change_events WHERE id = $1", [poison_id]) end)

    assert {:error, error} = UserDrainWorker.drain()
    assert Exception.message(error) =~ "{:ingest_failed, #{poison_id}, :no_row_image}"

    # Its own batch is rolled back whole; the ones ahead of it have committed.
    assert waiting() in 1..25

    assert [[nil]] =
             rows("SELECT processed_at FROM legacy_change_events WHERE id = $1", [poison_id])
  end

  test "the seed the `test` alias runs leaves no event waiting" do
    run_setup!(test_alias_setup())
    assert waiting() == 0

    # The trigger is back on: the legacy application's next write is recorded.
    Repo.query!("UPDATE legacy.users SET updated_at = now() WHERE id = 1")
    assert waiting() == 1
  end

  test "the seed for development and demo data is recorded" do
    run_setup!([])

    [[users]] = rows("SELECT count(*) FROM legacy.users")
    assert users > 0
    assert waiting() == users
  end

  # The step as `mix.exs` spells it, so the alias is what is tested.
  defp test_alias_setup do
    step =
      Enum.find(
        Mix.Project.config()[:aliases][:test],
        &(is_binary(&1) and String.starts_with?(&1, "ash_enterprise.legacy.setup"))
      )

    ["ash_enterprise.legacy.setup" | args] = OptionParser.split(step)
    args
  end

  defp run_setup!(args) do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Quiet)
    Mix.Task.rerun("ash_enterprise.legacy.setup", args)
    Mix.shell(shell)
  end

  defp rows(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp waiting do
    [[count]] = rows("SELECT count(*) FROM legacy_change_events WHERE processed_at IS NULL")
    count
  end

  defp insert_legacy_users!(login, count) do
    rows(
      """
      INSERT INTO legacy.users (login, email, first_name, last_name, state, created_at, updated_at)
      SELECT $1 || '-' || n, $1 || '-' || n || '@corp.example', 'Back', 'Log', 'active', now(), now()
        FROM generate_series(1, $2::int) AS n
      RETURNING id
      """,
      [login, count]
    )
    |> List.flatten()
  end

  # Removes what the test committed: the legacy rows, the ledger events they caused (the delete
  # writes one more each, so the events go last), and the projections.
  defp clean_up!(login) do
    ids =
      rows("DELETE FROM legacy.users WHERE starts_with(login, $1) RETURNING id", [login <> "-"])
      |> List.flatten()

    Repo.query!("DELETE FROM projected_users WHERE legacy_id = ANY($1)", [ids])

    Repo.query!("DELETE FROM legacy_change_events WHERE (primary_key->>'id')::bigint = ANY($1)", [
      ids
    ])
  end
end
