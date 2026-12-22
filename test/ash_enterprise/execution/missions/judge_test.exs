defmodule AshEnterprise.Execution.Missions.JudgeTest do
  @moduledoc """
  The judged stage of a mission's done-condition (`AshEnterprise.Execution.Missions.Judge`):
  the `ash_acceptance` judge with `AshJudgments.Acceptance` deciding over an
  `ash_judgments` profile, on a stand-in wire (`AshEnterprise.Test.Execution.JudgeWire`)
  and stub recall and rerank (`AshEnterprise.Test.Acceptance.StubJudge`). No live model.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Execution.Missions.Judge
  alias AshEnterprise.SystemOne
  alias AshEnterprise.Test.Acceptance.StubJudge
  alias AshEnterprise.Test.Execution.JudgeWire

  @criterion %{
    "id" => "note/AC-reads-well",
    "version" => 1,
    "wording" => "The answer says the note was recorded."
  }

  setup do
    saved =
      for key <- [:region, :profiles, :model_routes],
          do: {key, Application.get_env(:ash_judgments, key)}

    judge = Application.get_env(:ash_enterprise, Judge)

    Application.put_env(:ash_judgments, :region, :ca)
    # One host: the test profile's own base_url, not the configured route map.
    Application.delete_env(:ash_judgments, :model_routes)

    Application.put_env(:ash_judgments, :profiles, [
      [
        name: :mission_judge_test,
        model: "synthetic-judge",
        base_url: {:system, "AE_MISSION_JUDGE_TEST_URL", "http://judge.invalid/v1"},
        api_key: {:system, "AE_MISSION_JUDGE_TEST_KEY", "in-zone-no-key"},
        residency: :in_cluster,
        region: :ca
      ]
    ])

    Judge.reset()

    on_exit(fn ->
      for {key, value} <- saved do
        if value == nil,
          do: Application.delete_env(:ash_judgments, key),
          else: Application.put_env(:ash_judgments, key, value)
      end

      if judge,
        do: Application.put_env(:ash_enterprise, Judge, judge),
        else: Application.delete_env(:ash_enterprise, Judge)

      JudgeWire.reset()
      Judge.reset()
    end)

    :ok
  end

  defp configure!(opts \\ []) do
    instrument =
      {AshJudgments.Acceptance, profile: :mission_judge_test, req_llm: JudgeWire, concurrency: 1}

    [embedder: embedder, reranker: reranker, decider: _, verdicter: _] =
      StubJudge.config(pid: self())

    Application.put_env(:ash_enterprise, Judge,
      residency: Keyword.get(opts, :residency, :in_cluster),
      judge: [
        embedder: embedder,
        reranker: reranker,
        decider: instrument,
        verdicter: instrument,
        ledger: {AshJudgments.Acceptance.Ledger, resource: AshEnterprise.SystemOne.Judgment}
      ]
    )
  end

  defp evidence do
    {:ok,
     AshAcceptance.AgentRun.new!(%{
       "id" => Ecto.UUID.generate(),
       "agent" => "synthetic-note-taker",
       "status" => "completed",
       "answer" => "SYNTHETIC: the note was recorded.",
       "tool_calls" => [%{"name" => "clinic_note_record", "ok" => true}]
     })}
  end

  # The judge's rows in the ledger, read back through Ash as `admin` in their tenant.
  defp ledger_rows(admin) do
    SystemOne.list_judgments!(
      actor: admin.actor,
      tenant: admin.tenant,
      query: [filter: [family: "ash_acceptance", subject_id: @criterion["id"]]]
    )
  end

  describe "a mission run" do
    setup do
      in_zone!()
      clinic = clinic!()
      version = published!(clinic)
      AshEnterprise.Test.Execution.Authority.start_grant!(clinic.admin, clinic.admin, agent())
      %{clinic: clinic, version: version}
    end

    defp run_under_judged_mission!(%{clinic: %{admin: admin}, version: version}) do
      criteria = [@criterion]

      mission =
        Execution.define_mission!(
          %{
            goal_item: "clinic/record-a-note",
            criteria: criteria,
            criteria_lock: Missions.criteria_lock(criteria),
            agent_key: agent(),
            agent_version_id: version.id
          },
          actor: admin.actor,
          tenant: admin.tenant
        )

      mission =
        Execution.approve_mission!(mission, Approval.shown_digest(mission),
          actor: admin.actor,
          tenant: admin.tenant
        )

      script!([{:text, ~s({"done": true})}])

      run =
        Execution.start_agent_run!(
          agent(),
          "SYNTHETIC: record the panel.",
          %{mission_id: mission.id},
          actor: admin.actor,
          tenant: admin.tenant
        )

      for _round <- 1..5 do
        Oban.drain_queue(queue: :agent_runs)
        Oban.drain_queue(queue: :execution)
      end

      run(run)
    end

    test "with no certified band table, the model's supports is review: a person decides",
         ctx do
      configure!()

      run = run_under_judged_mission!(ctx)

      assert {run.status, run.blocked_on} == {:waiting, :review}
      assert run.verdict["verdict"] == "review"
      assert [%{"stage" => "judged", "verdict" => "review"} = entry] = run.verdict["criteria"]
      assert Enum.any?(entry["reasons"], &(&1 =~ "a person decides"))

      %{admin: admin} = ctx.clinic

      # Every decision and the verdict were recorded in the app's judgment ledger, in the
      # mission's tenant, before they were used.
      rows = ledger_rows(admin)

      assert rows |> Enum.map(& &1.answer_kind) |> Enum.uniq() |> Enum.sort() == [
               :choice,
               :evidence
             ]

      assert Enum.all?(rows, &(&1.organization_id == admin.tenant))
      assert Enum.all?(rows, &(&1.question_id == "ash_acceptance:#{@criterion["id"]}#judged"))
      assert Enum.all?(rows, &(&1.run_id == run.id))

      verdict = Enum.find(rows, &(&1.answer_kind == :evidence))
      assert verdict.value == "supports"
      assert verdict.state_ref["band"] == "review"
      assert verdict.state_ref["band_table_version"] == nil

      # Another tenant reads none of them.
      other = clinic!()
      assert ledger_rows(other.admin) == []

      decided =
        Execution.decide_agent_run!(run, :accept, actor: admin.actor, tenant: admin.tenant)

      assert decided.status == :completed
    end

    test "a judge that goes down is insufficient, never met", ctx do
      configure!()
      # Ready the judge while its instrument answers, then take the instrument away.
      assert {:ok, %{"verdict" => "review"}} =
               Judge.verdict(@criterion, evidence: evidence(), tenant: ctx.clinic.admin.tenant)

      JudgeWire.put(:down)

      run = run_under_judged_mission!(ctx)

      assert {run.status, run.blocked_on} == {:waiting, :review}
      assert run.verdict["verdict"] == "insufficient"
      assert [%{"stage" => "judged", "verdict" => "insufficient"}] = run.verdict["criteria"]
    end
  end

  test "off: a judged criterion waits on a person, and nothing is called" do
    Application.delete_env(:ash_enterprise, Judge)

    assert %{
             "verdict" => "insufficient",
             "reasons" => ["no judge is configured: a person decides"]
           } =
             Judge.verdict(@criterion, evidence: evidence())

    refute_received {:judge_called, _, _}
  end

  test "a judge that cannot ready is insufficient with the reason" do
    configure!()
    JudgeWire.put(:down)

    assert %{"verdict" => "insufficient", "reasons" => ["the judge is unavailable: " <> _]} =
             Judge.verdict(@criterion, evidence: evidence())
  end

  test "no evidence is insufficient, and nothing is called" do
    configure!()

    assert %{"verdict" => "insufficient", "reasons" => ["no evidence: SYNTHETIC: store down"]} =
             Judge.verdict(@criterion, evidence: {:error, "SYNTHETIC: store down"})

    refute_received {:judge_called, _, _}
  end

  test "a sub-processor judge never judges for a tenant that has not opted in" do
    configure!(residency: :sub_processor)

    assert %{"verdict" => "insufficient", "reasons" => [reason]} =
             Judge.verdict(@criterion, evidence: evidence(), tenant: Ecto.UUID.generate())

    assert reason =~ "sub_processor"
    refute_received {:judge_called, _, _}
  end
end
