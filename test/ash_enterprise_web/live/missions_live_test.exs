defmodule AshEnterpriseWeb.MissionsLiveTest do
  @moduledoc """
  `/app/missions` and `/app/missions/:id` (`AshEnterpriseWeb.MissionsLive`): there with the
  `ont_missions` flag, to read and nothing else, and no page at all without it. SYNTHETIC
  data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.Execution.Missions
  import AshEnterprise.Test.Execution.Runs, only: [clinic!: 0, published!: 1, in_zone!: 0]
  import Phoenix.LiveViewTest

  alias AshAgent.Mission.Approval
  alias AshEnterprise.{Execution, Flags, Surfaces}
  alias AshEnterprise.Test.Execution.{Authority, Runs}

  @path "/app/missions"

  setup do
    in_zone!()
    clinic = clinic!()
    version = published!(clinic)
    Authority.start_grant!(clinic.admin, clinic.admin, Runs.agent())

    mission =
      mission!(clinic.admin, version, [criterion("a"), criterion("b"), judged("c")],
        goal: "SYNTHETIC: the note is kept"
      )

    run =
      clinic.admin
      |> start!(mission)
      |> ended!(
        mission,
        %{"a" => "met", "b" => {"not_met", ["max_steps (0) is out: 5 steps"]}},
        status: :failed,
        error_code: "criteria_not_met"
      )

    %{
      admin: clinic.admin,
      approver: clinic.approver,
      nurse: clinic.nurse,
      mission: mission,
      run: run,
      version: version
    }
  end

  defp flag!(admin, state),
    do: Flags.set_flag!("ont_missions", %{state: state}, actor: admin.actor, tenant: admin.tenant)

  defp sign_in(person) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp answered!(view, call_id) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    unless Enum.any?(
             messages,
             &match?(%{"agentFunctionResponse" => %{"functionCallId" => ^call_id}}, &1)
           ),
           do: answered!(view, call_id)
  end

  defp surface(view, id) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    Enum.find_value(messages, fn
      %{"createSurface" => %{"surfaceId" => ^id} = surface} -> surface
      _other -> nil
    end) || surface(view, id)
  end

  describe "without the flag" do
    test "neither address is a page, for anyone", ctx do
      for person <- [ctx.admin, ctx.nurse], path <- [@path, "#{@path}/#{ctx.mission.id}"] do
        assert_raise AshEnterpriseWeb.SurfaceDoor.Unrouted, fn -> live(sign_in(person), path) end

        # What a browser gets.
        assert_error_sent 404, fn -> get(sign_in(person), path) end
      end
    end

    test "no menu, launcher or helper names it", ctx do
      refute Surfaces.open?(Surfaces.fetch!(:missions), ctx.admin.actor)
      {:ok, _view, html} = live(sign_in(ctx.admin), "/app")
      refute html =~ @path
      assert html =~ "/app/explorer" or html =~ "/app/tasks"
    end
  end

  describe "with the flag" do
    setup ctx do
      flag!(ctx.admin, :on)
      :ok
    end

    test "the list says where each stands, and a row opens its mission", ctx do
      {:ok, _view, html} = live(sign_in(ctx.admin), "/app")
      assert html =~ @path

      {:ok, view, _html} = live(sign_in(ctx.admin), @path)
      surface = surface(view, "missions")

      assert [record] = surface["dataModel"]["records"]
      assert record["goal"] == "SYNTHETIC: the note is kept"
      assert record["standing_text"] == "Ended: a criterion was not met"
      assert record["criteria_count"] == "1 of 3 criteria met, 1 not met, 1 not known"
      assert record["_row_link_href"] == "#{@path}/#{ctx.mission.id}"
    end

    test "a mission shows each criterion with its verdict, and its approver acts on none", ctx do
      {:ok, view, _html} = live(sign_in(ctx.admin), "#{@path}/#{ctx.mission.id}")
      surface = surface(view, "mission")
      data = surface["dataModel"]

      assert %{"goal" => "SYNTHETIC: the note is kept"} = data["detail"]["mission"]

      # What the check found is said in words, never as the rule recorded it, and a verdict that
      # is not known has why in its place: each row has the one or the other.
      assert [
               %{
                 "wording" => "SYNTHETIC: a",
                 "found" => "It took at most 4 steps.",
                 "why" => nil
               },
               %{
                 "wording" => "SYNTHETIC: b",
                 "found" => "It took more than 4 steps.",
                 "why" => nil
               },
               %{"wording" => "SYNTHETIC: c", "found" => nil, "why" => c}
             ] = data["records"]["criteria"]

      assert c =~ "stopped at a criterion that was not met"

      # The row leaves out the one it does not have, with its caption.
      columns =
        surface["components"]
        |> Enum.find(
          &(&1["component"] == "dataGrid" and
              Enum.any?(&1["columns"], fn column -> column["path"] == "why" end))
        )

      assert %{"why" => true, "found" => true} =
               Map.new(columns["columns"], &{&1["path"], &1["hideEmpty"]})
               |> Map.take(["why", "found"])

      refute inspect(data, limit: :infinity) =~ "max_steps"

      # What happened in the run names no record, module or code.
      events = Enum.map(data["records"]["events"], & &1["what"])
      assert "Run of #{Runs.agent()}, ended: a criterion was not met" in events
      refute Enum.any?(events, &(&1 =~ ~r/run:|AshEnterprise|criteria_not_met|stream_text/))

      # What happened is a timeline, each row led by its moment, written as the page's other
      # dates are.
      assert Enum.any?(data["records"]["events"], &(&1["_timeline_at"] != ""))

      assert %{
               "variant" => "caption",
               "@metadata" => %{"extensions" => %{"ash_a2ui" => %{"format" => "datetime"}}}
             } =
               Enum.find(surface["components"], &(&1["text"] == %{"@path" => "_timeline_at"}))

      # A criterion's only acts are a review's, and the one who approved the mission is offered
      # none of them; nothing else on the page acts.
      assert Enum.all?(data["records"]["criteria"], &(&1["_actions"] == []))

      drawn = inspect(surface["components"], limit: :infinity)

      for action <- ~w(bulk_invoke submit_form start_create page_action),
          do: refute(drawn =~ inspect(action))
    end

    test "it follows its run", ctx do
      {:ok, view, _html} = live(sign_in(ctx.admin), "#{@path}/#{ctx.mission.id}")
      surface(view, "mission")

      Ash.Seed.update!(ctx.run, %{verdict: nil})
      Phoenix.PubSub.broadcast(AshEnterprise.PubSub, "agent_runs:#{ctx.run.id}", :moved)

      assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
      assert inspect(messages, limit: :infinity) =~ "The run ended without a verdict."
    end

    test "its sentences are in the language of the page", ctx do
      conn = ctx.admin |> sign_in() |> Plug.Conn.put_req_header("accept-language", "fr")
      {:ok, view, _html} = live(conn, @path)

      assert [%{"criteria_count" => "1 sur 3 critères remplis, 1 non rempli, 1 inconnu"}] =
               surface(view, "missions")["dataModel"]["records"]

      {:ok, view, _html} = live(conn, "#{@path}/#{ctx.mission.id}")
      data = surface(view, "mission")["dataModel"]

      assert [
               %{"found" => "Il a pris au plus 4 étapes."},
               %{"found" => "Il a pris plus de 4 étapes."},
               %{"why" => "Non mesuré : " <> _}
             ] = data["records"]["criteria"]

      assert "Exécution de #{Runs.agent()}, terminée : un critère n’a pas été rempli" in Enum.map(
               data["records"]["events"],
               & &1["what"]
             )
    end

    test "the agent is named by its version's label, in the language of the page", ctx do
      # The note taker declares no label: give its version the licence reader's, whose
      # French is in the catalog.
      Ash.Seed.update!(ctx.version, %{label: "Licence reader"})

      {:ok, view, _html} = live(sign_in(ctx.admin), @path)
      assert [%{"agent" => "Licence reader"}] = surface(view, "missions")["dataModel"]["records"]

      {:ok, view, _html} = live(sign_in(ctx.admin), "#{@path}/#{ctx.mission.id}")
      data = surface(view, "mission")["dataModel"]

      assert %{"agent" => "Licence reader"} = data["detail"]["mission"]

      assert "Run of Licence reader, ended: a criterion was not met" in Enum.map(
               data["records"]["events"],
               & &1["what"]
             )

      conn = ctx.admin |> sign_in() |> Plug.Conn.put_req_header("accept-language", "fr")
      {:ok, view, _html} = live(conn, "#{@path}/#{ctx.mission.id}")
      data = surface(view, "mission")["dataModel"]

      assert %{"agent" => "Lecteur de licences"} = data["detail"]["mission"]

      assert "Exécution de Lecteur de licences, terminée : un critère n’a pas été rempli" in Enum.map(
               data["records"]["events"],
               & &1["what"]
             )
    end

    test "a goal and a criterion the catalog knows are shown in the language of the page", ctx do
      # As the demo writes them (`AshEnterprise.Execution.Missions.DemoData`).
      mission =
        mission!(
          ctx.admin,
          ctx.version,
          [criterion("both-read", %{"wording" => "The agent reads the documents"})],
          goal: "Check a licence in a single look"
        )

      conn = ctx.admin |> sign_in() |> Plug.Conn.put_req_header("accept-language", "fr")
      {:ok, view, _html} = live(conn, "#{@path}/#{mission.id}")
      data = surface(view, "mission")["dataModel"]

      assert %{"goal" => "Vérifier une licence d’un seul coup d’œil"} = data["detail"]["mission"]
      assert [%{"wording" => "L’agent lit les documents"}] = data["records"]["criteria"]
      assert page_title(view) =~ "Vérifier une licence d’un seul coup d’œil"

      # Only what is shown is translated: the mission keeps what it was approved over.
      stored =
        Ash.get!(AshEnterprise.Execution.Mission, mission.id,
          authorize?: false,
          tenant: ctx.admin.tenant
        )

      assert stored.goal_item == "Check a licence in a single look"
      assert [%{"wording" => "The agent reads the documents"}] = stored.criteria
      assert stored.criteria_lock == mission.criteria_lock

      # A goal the catalog does not know is shown as it was written, in any language.
      {:ok, view, _html} = live(conn, "#{@path}/#{ctx.mission.id}")

      assert %{"goal" => "SYNTHETIC: the note is kept"} =
               surface(view, "mission")["dataModel"]["detail"]["mission"]
    end

    test "one the reader may not read answers as one that is not there", ctx do
      answers =
        for id <- [ctx.mission.id, Ash.UUID.generate(), "nothing"] do
          assert {:error, {:live_redirect, %{to: @path, flash: flash}}} =
                   live(sign_in(ctx.nurse), "#{@path}/#{id}")

          flash
        end

      assert [%{"error" => _}] = Enum.uniq(answers)

      {:ok, view, _html} = live(sign_in(ctx.nurse), @path)
      assert surface(view, "missions")["dataModel"]["records"] == []
    end
  end

  describe "reviewing a criterion" do
    setup ctx do
      flag!(ctx.admin, :on)

      # The administrator defines it and runs it; a colleague approves it, so the administrator
      # may review it and the colleague may not.
      draft =
        mission!(ctx.admin, ctx.version, [criterion("a"), criterion("b"), judged("c")],
          goal: "SYNTHETIC: the note is kept",
          approve?: false
        )

      mission =
        Execution.approve_mission!(draft, Approval.shown_digest(draft),
          actor: ctx.approver.actor,
          tenant: ctx.approver.tenant
        )

      ctx.admin
      |> start!(mission)
      |> ended!(mission, %{"a" => "met", "b" => "not_met"},
        status: :failed,
        error_code: "criteria_not_met"
      )

      %{reviewed: mission}
    end

    test "the acts are offered to one who may review, and never to the approver", ctx do
      path = "#{@path}/#{ctx.reviewed.id}"

      {:ok, view, _html} = live(sign_in(ctx.approver), path)
      rows = surface(view, "mission")["dataModel"]["records"]["criteria"]
      assert Enum.map(rows, & &1["_actions"]) == [[], [], []]

      {:ok, view, _html} = live(sign_in(ctx.admin), path)
      rows = surface(view, "mission")["dataModel"]["records"]["criteria"]
      assert Enum.map(rows, & &1["_actions"]) == [["accept"], [], ["waive"]]
    end

    test "waiving from the page records it, and the row says by whom and why", ctx do
      {:ok, view, _html} = live(sign_in(ctx.admin), "#{@path}/#{ctx.reviewed.id}")
      _bootstrap = surface(view, "mission")

      call =
        AshEnterprise.A2uiMessage.ash_action(
          "mission",
          "invoke",
          %{
            "action" => "waive",
            "recordId" => "#{ctx.reviewed.id}/2",
            "component" => "criteria",
            "values" => %{"reason" => "SYNTHETIC: read by hand"}
          },
          source: "mission"
        )

      render_hook(view, "a2ui:message", call)
      answered!(view, call["callAgentFunction"]["functionCallId"])

      assert [%{decision: :waive, criterion: "c", reason: "SYNTHETIC: read by hand"}] =
               Execution.list_criterion_reviews!(actor: ctx.admin.actor, tenant: ctx.admin.tenant)

      {:ok, view, _html} = live(sign_in(ctx.admin), "#{@path}/#{ctx.reviewed.id}")
      surface = surface(view, "mission")

      assert %{"reviewed" => reviewed, "_actions" => []} =
               Enum.at(surface["dataModel"]["records"]["criteria"], 2)

      assert reviewed =~ "Waived by"
      assert reviewed =~ "SYNTHETIC: read by hand"
    end
  end
end
