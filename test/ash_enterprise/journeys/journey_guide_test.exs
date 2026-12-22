defmodule AshEnterprise.Journeys.JourneyGuideTest do
  @moduledoc """
  The guides as `AshEnterprise.Journeys.JourneyGuide` serves them, through the three
  journey tools on `/mcp` (`list_journeys`, `journeys_for_surface`, `get_journey`)
  and the guide list (`AshEnterprise.Surfaces`). What must not happen comes first: a
  reader shown a guide whose surfaces they cannot open, a policy check that queries,
  steps given for a guide no approved run proves, and a proof that is not the
  approved run's.

  The audience tests configure `AshEnterprise.Test.AuditJourney`, whose main persona
  acts on the audit trail, beside offboarding, so the suite is not async.

  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Assistant
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Journeys.{Audience, Offboarding}
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Test.AuditJourney
  alias AshJourneys.{Lock, Manifest}

  @offboarding "revoke_a_leavers_access"
  @audit "read_an_audit_entry"

  setup do
    admin = tenant!()

    %{
      admin: admin,
      # No grants: every signed-in person can open users, so offboarding is theirs.
      reader: member!(admin, "Reader", []),
      # The audit trail's door needs a read grant on the event log.
      auditor: member!(admin, "Auditor", [{EventLog, :read, :global}])
    }
  end

  defp configure!(key, value) do
    previous = Application.fetch_env(:ash_journeys, key)
    Application.put_env(:ash_journeys, key, value)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ash_journeys, key, value)
        :error -> Application.delete_env(:ash_journeys, key)
      end
    end)
  end

  defp with_audit_journey(_context), do: configure!(:journeys, [Offboarding, AuditJourney])

  defp call_tool(conn, user, name, input) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> post("/mcp", %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => name, "arguments" => %{"input" => input}}
    })
    |> json_response(200)
    |> case do
      %{"result" => %{"isError" => false, "content" => [%{"text" => text}]}} -> JSON.decode!(text)
      other -> flunk("#{name} answered #{inspect(other)}")
    end
  end

  defp ids(guides), do: guides |> List.wrap() |> Enum.map(& &1["id"]) |> Enum.sort()

  # A guide entry for `journey`, as the registry derives one for an approved journey.
  defp guide_entry(id, module) do
    %{Surfaces.fetch!(:"guide_#{@offboarding}") | journey: {module, String.to_existing_atom(id)}}
  end

  describe "who sees a guide" do
    setup :with_audit_journey

    test "a member who cannot open the surface a guide acts on sees it in none of the three tools",
         %{conn: conn, reader: reader, auditor: auditor} do
      refute @audit in ids(call_tool(conn, reader.user, "list_journeys", %{"locale" => "en"}))

      assert call_tool(conn, reader.user, "journeys_for_surface", %{
               "surface" => "audit",
               "locale" => "en"
             }) == []

      assert call_tool(conn, reader.user, "get_journey", %{"id" => @audit, "locale" => "en"}) ==
               []

      # The same three answers for someone the audit trail's door admits.
      assert @audit in ids(call_tool(conn, auditor.user, "list_journeys", %{"locale" => "en"}))

      assert ids(
               call_tool(conn, auditor.user, "journeys_for_surface", %{
                 "surface" => "audit",
                 "locale" => "en"
               })
             ) == [@audit]

      assert [%{"id" => @audit}] =
               call_tool(conn, auditor.user, "get_journey", %{"id" => @audit, "locale" => "en"})
    end

    test "nor in the guide list: a guide's door is its audience", %{
      reader: reader,
      auditor: auditor
    } do
      refute Surfaces.open?(guide_entry(@audit, AuditJourney), reader.actor)
      assert Surfaces.open?(guide_entry(@audit, AuditJourney), auditor.actor)

      # The registry's guide, offboarding, is in the reader's guide list: they can
      # open users.
      assert Enum.any?(
               Surfaces.openable(reader.actor),
               &(&1.key == :"guide_#{@offboarding}")
             )
    end

    test "only the main persona's acting surfaces count" do
      {:ok, declared} = Lock.declared()

      # The member's step opens the launcher, and the leaver's lands on sign in:
      # neither is a surface the guide acts on.
      assert Audience.acts_on(declared[@audit]) == {:ok, ["audit"]}
      assert Audience.acts_on(declared[@offboarding]) == {:ok, ["users"]}
    end

    test "nobody signed in sees no guide" do
      assert Assistant.list_journeys!("en", actor: nil) == []

      assert "en"
             |> Assistant.list_journeys!(authorize?: false)
             |> Enum.map(& &1.id)
             |> Enum.sort() ==
               [@audit, @offboarding]
    end
  end

  test "authorization issues no query", %{reader: reader, auditor: auditor} do
    configure!(:journeys, [Offboarding, AuditJourney])
    handler = "journey-guide-queries-#{System.unique_integer([:positive])}"
    test_pid = self()

    :telemetry.attach(
      handler,
      [:ash_enterprise, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:queried, metadata[:source]})
      end,
      nil
    )

    try do
      for %{actor: actor} <- [reader, auditor] do
        Audience.ids(actor)
        Assistant.list_journeys!("en", actor: actor)
        Assistant.journeys_for_surface!("audit", "en", actor: actor)
        Assistant.get_journey("revoke_a_leavers_access", "en", actor: actor)
        Surfaces.open?(guide_entry(@audit, AuditJourney), actor)
      end
    after
      :telemetry.detach(handler)
    end

    refute_received {:queried, _source}
  end

  describe "a tool's answer" do
    @tag :tmp_dir
    test "for a journey whose lock entry is stale gives no steps and says why",
         %{conn: conn, reader: reader, tmp_dir: tmp_dir} do
      root = Application.app_dir(:ash_enterprise)
      {:ok, lock} = Lock.read(root)
      lock_file = Path.join(tmp_dir, "priv/journeys/journeys.lock.json")
      File.mkdir_p!(Path.dirname(lock_file))

      # The approved English run now proves another declaration than the current one.
      stale =
        Path.join(root, "priv/journeys/journeys.lock.json")
        |> File.read!()
        |> JSON.decode!()
        |> put_in(["journeys", @offboarding, "en", "hash"], String.duplicate("0", 64))

      File.write!(lock_file, JSON.encode!(stale))
      assert lock.journeys[@offboarding]["en"] != nil
      configure!(:root, tmp_dir)

      [guide] =
        call_tool(conn, reader.user, "get_journey", %{"id" => @offboarding, "locale" => "en"})

      assert guide["status"] == "stale"
      assert guide["steps"] == nil
      assert guide["proof"] == nil
      assert [reason] = guide["reasons"]
      assert reason =~ "stale; the approved run proves 0000"

      listed =
        call_tool(conn, reader.user, "list_journeys", %{"locale" => "en"})
        |> Enum.find(&(&1["id"] == @offboarding))

      assert listed["status"] == "stale" and listed["steps"] == nil
    end

    test "cites the commit and run id the approved run's manifest recorded",
         %{conn: conn, reader: reader} do
      root = Application.app_dir(:ash_enterprise)

      for locale <- ["en", "fr"] do
        {:ok, manifest} =
          Lock.approved_dir(root, locale, @offboarding)
          |> Path.join(Manifest.file_name())
          |> Manifest.read()

        for {name, input} <- [
              {"get_journey", %{"id" => @offboarding, "locale" => locale}},
              {"journeys_for_surface", %{"surface" => "users", "locale" => locale}},
              {"list_journeys", %{"locale" => locale}}
            ] do
          guide =
            call_tool(conn, reader.user, name, input)
            |> List.wrap()
            |> Enum.find(&(&1["id"] == @offboarding))

          assert %{"status" => "proven", "proof" => proof, "steps" => [_ | _]} = guide
          assert proof["commit"] == manifest.commit
          assert proof["run_id"] == manifest.run_id
        end
      end
    end
  end
end
