defmodule AshEnterprise.Assistant.JourneyToolsTest do
  @moduledoc """
  The assistant's agent takes the three guide reads (`list_journeys`,
  `journeys_for_surface`, `get_journey`) into its loop: a run of a version published
  with them offers them, a run pinned to an earlier version does not, a "how do I…"
  turn answers from the approved run and cites it, and a guide its asker may not read
  never reaches the model.

  What must not happen comes first: a run offered tools its version never had, a guide
  handed to a reader the audience rule refuses, steps handed back for a guide no
  approved run proves, and a call with a missing or unknown input read as an answer.

  The audience tests configure `AshEnterprise.Test.AuditJourney` beside offboarding,
  so the suite is not async. A scripted stand-in for the in-zone model; synthetic data
  and synthetic model output only, nothing reaches a network.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.Assistant.{Agent, Ask, Turn}
  alias AshEnterprise.Journeys.Offboarding
  alias AshEnterprise.Test.AssistantFixtures, as: F
  alias AshEnterprise.Test.AssistantFixtures.ScriptedModel
  alias AshEnterprise.Test.{AuditJourney, EarlierAssistant}
  alias AshEnterprise.Test.Execution.{Authority, Runs}
  alias AshJourneys.{Lock, Manifest}

  @guide_tools ["list_journeys", "journeys_for_surface", "get_journey"]
  @offboarding "revoke_a_leavers_access"
  @audit "read_an_audit_entry"

  setup do
    F.in_zone!()
    %{ctx: F.tenant!()}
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

  defp call(name, input), do: {name, %{"input" => input}}

  # Every model request this process has been sent so far: `{messages, tool names}`.
  defp requests do
    receive do
      {:model_request, messages, tools, _opts} -> [{messages, tools} | requests()]
    after
      0 -> []
    end
  end

  # The tool results handed back to the model, decoded where they are JSON.
  defp tool_results(requests) do
    requests
    |> Enum.flat_map(fn {messages, _tools} -> Enum.filter(messages, &(&1.role == :tool)) end)
    |> Enum.map(&text/1)
    |> Enum.uniq()
  end

  defp text(%{content: parts}) when is_list(parts), do: Enum.map_join(parts, &(&1.text || ""))
  defp text(%{content: text}) when is_binary(text), do: text

  defp decoded(text) do
    case JSON.decode(text) do
      {:ok, rows} when is_list(rows) -> rows
      _not_rows -> flunk("expected the rows a read returns, got: #{text}")
    end
  end

  defp calls(%Turn{tool_calls: %{"calls" => calls}}), do: calls

  defp approved_manifest(locale, id) do
    {:ok, manifest} =
      Application.app_dir(:ash_enterprise)
      |> Lock.approved_dir(locale, id)
      |> Path.join(Manifest.file_name())
      |> Manifest.read()

    manifest
  end

  describe "which runs offer the guide reads" do
    test "a run pinned to a version published without them neither offers nor runs them; the next version's runs do",
         %{ctx: ctx} do
      approver = F.colleague!(ctx, admin?: true)
      earlier = Runs.publish!(ctx, approver, EarlierAssistant)
      Authority.start_grant!(ctx, ctx, "assistant")

      ScriptedModel.script!([
        {:tools, [call("get_journey", %{"id" => @offboarding, "locale" => "en"})]},
        {:text, "SYNTHETIC: I cannot look that up."},
        {:text, "SYNTHETIC: noted."}
      ])

      # Asked while only the earlier version is published: the run is pinned to it.
      old_thread = F.thread!(ctx)

      {:ok, %{run: old_run}} =
        Ask.ask(old_thread, "SYNTHETIC: how do I revoke a leaver's access?", F.opts(ctx))

      assert old_run.agent_version_id == earlier.id

      # The current code is published before that run takes its first step.
      current = Runs.publish!(ctx, approver, Agent)
      assert current.version > earlier.version

      assert {:ok, %Turn{} = answer} = F.answer!(ctx, old_thread, old_run)
      [{_messages, tools} | _rest] = requests() |> Enum.reverse()

      # Its version's tools, not the code's: no guide read was offered, and the call
      # naming one was refused, not run.
      assert Enum.sort(tools) == ["calendar_events", "compose_surface", "my_tasks"]
      assert [%{"name" => "get_journey", "ok" => false}] = calls(answer)
      assert Runs.invocations(old_run) == []

      # A run started now is pinned to the current version and offers all three.
      {:ok, %{run: new_run}} =
        Ask.ask(F.thread!(ctx), "SYNTHETIC: what is on this week?", F.opts(ctx))

      assert new_run.agent_version_id == current.id
      F.run_out!(new_run)
      [{_messages, tools}] = requests()
      assert Enum.all?(@guide_tools, &(&1 in tools))
    end

    test "the agent's declared toolset names the three guide reads, and its limits are unchanged" do
      {:ok, declaration} = AshAgent.Agent.declaration(Agent)

      targets = Enum.map(declaration.tools, fn {resource, action} -> {resource, action} end)

      for action <- [:read, :for_surface, :get],
          do: assert({AshEnterprise.Journeys.JourneyGuide, action} in targets)

      assert Map.new(declaration.limits) == %{
               max_steps: 6,
               max_tool_calls: 12,
               deadline: [minutes: 5],
               token_budget: 200_000,
               max_repairs: 1
             }
    end
  end

  describe "a \"how do I\" turn" do
    setup %{ctx: ctx} do
      F.published!(ctx)
      :ok
    end

    test "reads the guide in its loop and answers with the approved run's commit and run id",
         %{ctx: ctx} do
      manifest = approved_manifest("en", @offboarding)
      proof = "Proven by run #{manifest.run_id} at commit #{manifest.commit}."

      ScriptedModel.script!([
        {:tools, [call("journeys_for_surface", %{"surface" => "users", "locale" => "en"})]},
        {:tools, [call("get_journey", %{"id" => @offboarding, "locale" => "en"})]},
        {:text, "SYNTHETIC: open Users, deactivate the leaver, confirm. " <> proof}
      ])

      assert {:ok, %Turn{status: :complete} = answer} =
               F.ask!(ctx, F.thread!(ctx), "How do I revoke a leaver's access?")

      assert [
               %{"name" => "journeys_for_surface", "ok" => true, "count" => surface_count},
               %{"name" => "get_journey", "ok" => true, "count" => 1}
             ] = calls(answer)

      assert surface_count >= 1
      assert answer.content =~ proof

      # Both reads ran in the loop as the person: tool results, no invocation.
      [run] = Ash.read!(AshEnterprise.Execution.Run, authorize?: false, tenant: ctx.tenant)
      assert Runs.invocations(run) == []

      # The proof the answer cites is the one the read handed the model.
      results = requests() |> tool_results()

      guide =
        results
        |> Enum.flat_map(&decoded/1)
        |> Enum.find(&(&1["id"] == @offboarding))

      assert %{"status" => "proven", "steps" => [_ | _], "proof" => handed} = guide
      assert handed["commit"] == manifest.commit
      assert handed["run_id"] == manifest.run_id
    end

    @tag :tmp_dir
    test "a guide whose approved run proves another declaration comes back with no steps",
         %{ctx: ctx, tmp_dir: tmp_dir} do
      root = Application.app_dir(:ash_enterprise)
      lock_file = Path.join(tmp_dir, "priv/journeys/journeys.lock.json")
      File.mkdir_p!(Path.dirname(lock_file))

      stale =
        Path.join(root, "priv/journeys/journeys.lock.json")
        |> File.read!()
        |> JSON.decode!()
        |> put_in(["journeys", @offboarding, "en", "hash"], String.duplicate("0", 64))

      File.write!(lock_file, JSON.encode!(stale))
      configure!(:root, tmp_dir)

      ScriptedModel.script!([
        {:tools, [call("get_journey", %{"id" => @offboarding, "locale" => "en"})]},
        {:text, "SYNTHETIC: that guide is not proven."}
      ])

      assert {:ok, %Turn{} = answer} =
               F.ask!(ctx, F.thread!(ctx), "How do I revoke a leaver's access?")

      assert [%{"name" => "get_journey", "ok" => true, "count" => 1}] = calls(answer)

      [guide] = requests() |> tool_results() |> Enum.flat_map(&decoded/1)
      assert guide["status"] == "stale"
      assert guide["steps"] in [nil, []]
      assert guide["proof"] == nil
      assert [reason] = guide["reasons"]
      assert reason =~ "stale"
    end

    test "a call with no locale is refused and handed back, and an unknown guide is no guide",
         %{ctx: ctx} do
      ScriptedModel.script!([
        {:tools, [call("get_journey", %{"id" => @offboarding})]},
        {:tools, [call("get_journey", %{"id" => "SYNTHETIC-no-such-guide", "locale" => "en"})]},
        {:text, "SYNTHETIC: there is no guide for that."}
      ])

      assert {:ok, %Turn{} = answer} =
               F.ask!(ctx, F.thread!(ctx), "SYNTHETIC: how do I do something unknown?")

      assert [
               %{"name" => "get_journey", "ok" => false},
               %{"name" => "get_journey", "ok" => true, "count" => 0}
             ] = calls(answer)

      results = requests() |> tool_results()
      refute Enum.any?(results, &(&1 =~ "proven"))
    end
  end

  describe "who a guide reaches through the loop" do
    setup %{ctx: ctx} do
      configure!(:journeys, [Offboarding, AuditJourney])
      # Holds no role: every signed-in person can open users, but not the audit trail.
      reader = F.colleague!(ctx)
      F.published!(ctx, [ctx, reader])
      %{reader: reader}
    end

    defp ask_for_the_audit_guide(person) do
      ScriptedModel.script!([
        {:tools,
         [
           call("get_journey", %{"id" => @audit, "locale" => "en"}),
           call("journeys_for_surface", %{"surface" => "audit", "locale" => "en"}),
           call("list_journeys", %{"locale" => "en"})
         ]},
        {:text, "SYNTHETIC: here is what I found."}
      ])

      {:ok, answer} = F.ask!(person, F.thread!(person), "How do I read an audit entry?")
      {answer, requests() |> tool_results()}
    end

    test "a reader who cannot open the audit trail is handed the guide by none of the three",
         %{reader: reader} do
      {answer, results} = ask_for_the_audit_guide(reader)

      assert [
               %{"name" => "get_journey", "ok" => true, "count" => 0},
               %{"name" => "journeys_for_surface", "ok" => true, "count" => 0},
               %{"name" => "list_journeys", "ok" => true}
             ] = calls(answer)

      refute Enum.any?(results, &(&1 =~ @audit))

      # The guide they may read is still handed back.
      assert Enum.any?(results, &(&1 =~ @offboarding))
    end

    test "an administrator, whom the audit trail's door admits, is handed it by all three",
         %{ctx: ctx} do
      {answer, _results} = ask_for_the_audit_guide(ctx)

      assert [
               %{"name" => "get_journey", "ok" => true, "count" => 1},
               %{"name" => "journeys_for_surface", "ok" => true, "count" => 1},
               %{"name" => "list_journeys", "ok" => true, "count" => 2}
             ] = calls(answer)
    end
  end
end
