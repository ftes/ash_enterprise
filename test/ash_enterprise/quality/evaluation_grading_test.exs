defmodule AshEnterprise.Quality.EvaluationGradingTest do
  @moduledoc """
  S1-97: a `start` suite run's answers are graded only in the designated evaluation
  tenant (`AshEnterprise.Quality.Evaluation`; S1-79, decision 6). S1-107: a grading that
  did not finish (never ran, retrying, or out of attempts) never reads as graded, nor
  as a pass.

  The judge path is the real one (generated judge action, host judge context, ledger,
  banding step, facts materialiser) with the model replaced through the grader's
  `:judgments` seam (`FakeReqLLM`, `FailingReqLLM` for a runtime that is down, or
  `PartlyFailingReqLLM` for one that goes down partway) and the band table by a resolver
  that admits. A job's attempts are its `attempt` (`perform_job/3`); `max_attempts` is
  the worker's, 3. No model is called. Every tenant, name and sentence is synthetic.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.Execution.Runs, except: [agent: 0]
  import AshEnterprise.Test.Quality.SuiteRuns

  require Ash.Query

  alias AshEnterprise.Execution.Release.Gate, as: ReleaseGate
  alias AshEnterprise.Quality
  alias AshEnterprise.Quality.{SuiteGate, SuiteRun.GradeWorker}
  alias AshEnterprise.SystemOne.Judgment
  alias AshEnterprise.SystemOne.TestSupport.{FailingReqLLM, FakeReqLLM, PartlyFailingReqLLM}
  alias AshEnterprise.Test.AssistantFixtures
  alias AshEnterprise.Test.Execution.{Authority, NoNetwork, Releases}
  alias AshEnterprise.Test.Quality.{BandTables, ReferralReplier}

  @instrument %{
    model_version: "winnow:12b",
    model_digest: "sha256:" <> String.duplicate("a", 64),
    runtime_version: "synthetic-runtime-1"
  }

  @cases ["first-answer", "second-answer"]

  setup do
    in_zone!()
    pause_queues!()
    :ok = NoNetwork.block!()
    System.put_env("S1_OLLAYA_GPU_BASE_URL", "http://127.0.0.1:11435")
    System.put_env("OLLAYA_API_KEY", "local-test-only")
    FakeReqLLM.reset_calls()

    on_exit(fn ->
      System.delete_env("S1_OLLAYA_GPU_BASE_URL")
      System.delete_env("OLLAYA_API_KEY")
    end)

    clinic = clinic!()
    Authority.start_grant!(clinic.admin, clinic.admin, agent())
    published!(clinic, %{}, ReferralReplier)
    %{clinic: clinic, suite: suite!(clinic, "clinic.replies", @cases)}
  end

  @doc false
  def admit_table(_family, _tenant, _inputs) do
    {:ok,
     %{
       band_table: %{
         "definition_key" => "judgments_band_agent_reply_style",
         "definition_version" => "1",
         "content_hash" => "sha256:" <> String.duplicate("c", 64),
         "definition_id" => Ash.UUID.generate(),
         "tenant_fork" => nil
       },
       outputs: %{"band" => "admit", "fact_value" => true},
       matched_rule_ids: ["rule_1"],
       decision_evaluation_id: Ash.UUID.generate()
     }}
  end

  defp grading(transport),
    do: [
      instrument: @instrument,
      grader_opts: [judgments: %{req_llm: transport}, resolver: &__MODULE__.admit_table/3]
    ]

  defp designate_clinic!(clinic, transport \\ FakeReqLLM),
    do: designate!(clinic.admin.organization.unique_name, grading(transport))

  defp grade!(suite_run, opts \\ []) do
    [job] = all_enqueued(worker: GradeWorker)
    assert job.args == %{"suite_run_id" => suite_run.id, "tenant" => suite_run.organization_id}
    perform_job(GradeWorker, job.args, opts)
  end

  defp judged(clinic, suite_run),
    do: Quality.get_suite_run!(suite_run.id, oban(clinic.tenant)).summary["judged"]

  # The family's band table, published and certified, so a report's verdict is
  # measured from the facts and says why when it is not.
  defp certified_band_table!, do: BandTables.certify!(BandTables.published!())

  defp judgments(clinic) do
    Judgment
    |> Ash.Query.filter(subject_type == ^Quality.subject_type())
    |> Ash.read!(tenant: clinic.tenant, authorize?: false)
  end

  defp statuses(clinic, suite_run) do
    for {_case_id, result} <- case_results(clinic, suite_run), score <- result.scores do
      {score["status"], score["unknown_reason"]}
    end
  end

  describe "in the evaluation tenant" do
    test "a finished run is graded by its job, its scores read what was admitted, and running the job again records no second judgment",
         %{clinic: clinic, suite: suite} do
      designate_clinic!(clinic)
      certified_band_table!()
      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      # Finish asks no model: the scores read what the facts say now, and grading waits.
      # Until its job has run, the report reads pending and is not measured (S1-107).
      assert FakeReqLLM.calls() == 0
      assert [_job] = all_enqueued(worker: GradeWorker)
      assert suite_run.summary["judged"]["grading"] == %{"status" => "pending"}
      assert Enum.all?(statuses(clinic, suite_run), &(&1 == {"unknown", "no_fact"}))

      assert {suite_run.summary["judged"]["verdict"],
              suite_run.summary["judged"]["verdict_reasons"]} ==
               {"unmeasured", ["grading_pending"]}

      assert :ok = grade!(suite_run)

      # The answers used no tool, so all eight questions are asked of each.
      asked = 8 * length(@cases)
      assert FakeReqLLM.calls() == asked
      assert length(judgments(clinic)) == asked

      graded = Quality.get_suite_run!(suite_run.id, oban(clinic.tenant))
      judged = graded.summary["judged"]

      assert judged["grading"] == %{"status" => "graded", "judged" => asked, "judge_errors" => 0}
      assert judged["replies"]["unknown"] == 0
      assert judged["gates"] == false

      # Graded, the report is measured from the facts.
      assert judged["verdict"] in ["pass", "fail"]

      # Every case's score is decided now, from a judgment of its answer.
      for {_case_id, result} <- case_results(clinic, suite_run), score <- result.scores do
        assert score["status"] in ["compliant", "violating"]
        assert [_judgment] = score["judgment_ids"]
        refute Map.has_key?(score, "fact_reason")
      end

      # The deterministic results are what finish recorded.
      assert graded.summary["quality"] == suite_run.summary["quality"]
      assert graded.summary["safety"] == suite_run.summary["safety"]

      # Running the job again asks no model and records no second judgment.
      recorded = judgments(clinic) |> Enum.map(& &1.id) |> Enum.sort()

      assert :ok = grade!(suite_run)

      assert FakeReqLLM.calls() == asked
      assert judgments(clinic) |> Enum.map(& &1.id) |> Enum.sort() == recorded
      again = judged(clinic, suite_run)
      assert again["grading"] == %{"status" => "graded", "judged" => 0, "judge_errors" => 0}
      assert Map.delete(again, "grading") == Map.delete(judged, "grading")
    end

    test "a model error leaves the scores unknown and the job retries; out of attempts it reads errored",
         %{clinic: clinic, suite: suite} do
      designate_clinic!(clinic, FailingReqLLM)
      certified_band_table!()
      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      assert {:error, _reason} = grade!(suite_run)
      assert FailingReqLLM.calls() == 8 * length(@cases)
      assert judgments(clinic) == []

      judged = Quality.get_suite_run!(suite_run.id, oban(clinic.tenant)).summary["judged"]

      assert judged["grading"] == %{
               "status" => "retrying",
               "reason" => "judge_errors",
               "judged" => 8 * length(@cases),
               "judge_errors" => 8 * length(@cases),
               "attempt" => 1,
               "max_attempts" => 3
             }

      assert judged["replies"] == %{"compliant" => 0, "violating" => 0, "unknown" => 2}

      assert {judged["verdict"], judged["verdict_reasons"]} ==
               {"unmeasured", ["grading_retrying"]}

      assert Enum.all?(statuses(clinic, suite_run), &(&1 == {"unknown", "no_fact"}))

      # The last attempt fails as well: nothing will try again (S1-107).
      assert {:error, _reason} = grade!(suite_run, attempt: 3)
      assert judgments(clinic) == []

      judged = judged(clinic, suite_run)

      assert judged["grading"] == %{
               "status" => "errored",
               "reason" => "judge_errors",
               "judged" => 8 * length(@cases),
               "judge_errors" => 8 * length(@cases),
               "attempt" => 3,
               "max_attempts" => 3
             }

      assert judged["certification"]["status"] == "certified"
      assert {judged["verdict"], judged["verdict_reasons"]} == {"unmeasured", ["grading_errored"]}
      assert judged["replies"] == %{"compliant" => 0, "violating" => 0, "unknown" => 2}

      # Each case reads errored: asked, never answered.
      for {_case_id, result} <- case_results(clinic, suite_run), score <- result.scores do
        assert {score["status"], score["unknown_reason"], score["fact_reason"]} ==
                 {"unknown", "grading_errored", "no_fact"}
      end
    end

    test "an instrument that cannot be identified judges nothing", %{clinic: clinic, suite: suite} do
      designate!(clinic.admin.organization.unique_name,
        instrument: fn -> {:error, :unreachable} end,
        grader_opts: [judgments: %{req_llm: FakeReqLLM}]
      )

      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      assert {:error, :instrument_unavailable} = grade!(suite_run)
      assert FakeReqLLM.calls() == 0
      assert judgments(clinic) == []

      judged = Quality.get_suite_run!(suite_run.id, oban(clinic.tenant)).summary["judged"]

      assert judged["grading"] == %{
               "status" => "retrying",
               "reason" => "instrument_unavailable",
               "attempt" => 1,
               "max_attempts" => 3
             }

      assert {:error, :instrument_unavailable} = grade!(suite_run, attempt: 3)

      assert %{"status" => "errored", "reason" => "instrument_unavailable", "attempt" => 3} =
               judged(clinic, suite_run)["grading"]

      assert Enum.all?(statuses(clinic, suite_run), &(&1 == {"unknown", "grading_errored"}))
    end

    test "grading never changes the deterministic gate or the release gate",
         %{clinic: clinic, suite: suite} do
      designate_clinic!(clinic)

      manifest =
        Releases.resolved!(clinic, "clinic.replies", [
          %{kind: "agent", key: agent()},
          %{kind: "suite", key: "clinic.replies"}
        ])

      suite_run =
        clinic
        |> started!(suite, %{release_manifest_id: manifest.id})
        |> then(&finished!(clinic, &1))

      before = ReleaseGate.check(manifest, clinic.tenant)

      suite_before =
        SuiteGate.result(suite, suite_run, Map.values(case_results(clinic, suite_run)))

      assert :ok = grade!(suite_run)
      graded = Quality.get_suite_run!(suite_run.id, oban(clinic.tenant))

      after_grading = ReleaseGate.check(manifest, clinic.tenant)
      suite_after = SuiteGate.result(suite, graded, Map.values(case_results(clinic, graded)))

      # The judged report moved from pending to graded; nothing else did.
      [entry_before] = before["suites"]
      [entry_after] = after_grading["suites"]
      assert entry_before["judged"]["grading"]["status"] == "pending"
      assert entry_after["judged"]["grading"]["status"] == "graded"

      # Everything but the report and the time of the check.
      drop = fn result ->
        result
        |> Map.delete("checked_at")
        |> Map.update!("suites", &Enum.map(&1, fn entry -> Map.delete(entry, "judged") end))
      end

      assert drop.(after_grading) == drop.(before)
      assert after_grading["passed"] == before["passed"]
      assert suite_after == suite_before

      assert {:ok, _asked} = Releases.request(clinic, manifest)
      assert Releases.reload(clinic, manifest).gate_result["passed"] == before["passed"]
    end
  end

  describe "a grading that does not finish (S1-107)" do
    test "a raise is recorded before it is raised again: retrying, then errored on the last attempt",
         %{clinic: clinic, suite: suite} do
      designate!(clinic.admin.organization.unique_name,
        instrument: fn -> raise "SYNTHETIC: the instrument profile is unreadable" end,
        grader_opts: [judgments: %{req_llm: FakeReqLLM}]
      )

      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      assert_raise RuntimeError, fn -> grade!(suite_run) end

      assert %{"status" => "retrying", "reason" => "exception"} =
               judged(clinic, suite_run)["grading"]

      assert_raise RuntimeError, fn -> grade!(suite_run, attempt: 3) end
      assert FakeReqLLM.calls() == 0

      judged = judged(clinic, suite_run)

      # The exception's module, never its message.
      assert judged["grading"] == %{
               "status" => "errored",
               "reason" => "exception",
               "error" => "RuntimeError",
               "attempt" => 3,
               "max_attempts" => 3
             }

      assert Enum.all?(statuses(clinic, suite_run), &(&1 == {"unknown", "grading_errored"}))
    end

    test "a partly graded run keeps what was decided, and reads retrying, then errored",
         %{clinic: clinic, suite: suite} do
      designate_clinic!(clinic, PartlyFailingReqLLM)
      certified_band_table!()
      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))
      [first, second] = @cases

      # The first case's eight questions are answered, then the runtime goes down.
      PartlyFailingReqLLM.answer_first(8)
      assert {:error, _reason} = grade!(suite_run)

      assert %{"status" => "retrying", "judged" => 16, "judge_errors" => 8} =
               judged(clinic, suite_run)["grading"]

      assert {"unmeasured", ["grading_retrying"]} ==
               {judged(clinic, suite_run)["verdict"],
                judged(clinic, suite_run)["verdict_reasons"]}

      # The last attempt asks only the second case's questions again, and fails.
      assert {:error, _reason} = grade!(suite_run, attempt: 3)
      judged = judged(clinic, suite_run)

      assert judged["grading"] == %{
               "status" => "errored",
               "reason" => "judge_errors",
               "judged" => 8,
               "judge_errors" => 8,
               "attempt" => 3,
               "max_attempts" => 3
             }

      assert judged["replies"]["unknown"] == 1
      assert judged["replies"]["compliant"] + judged["replies"]["violating"] == 1
      assert {judged["verdict"], judged["verdict_reasons"]} == {"unmeasured", ["grading_errored"]}

      results = case_results(clinic, suite_run)

      for score <- results[first].scores do
        assert score["status"] in ["compliant", "violating"]
        assert [_judgment] = score["judgment_ids"]
      end

      for score <- results[second].scores do
        assert {score["status"], score["unknown_reason"]} == {"unknown", "grading_errored"}
      end
    end

    test "a job that failed and then succeeded reads graded, and is measured",
         %{clinic: clinic, suite: suite} do
      designate_clinic!(clinic, FailingReqLLM)
      certified_band_table!()
      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      assert {:error, _reason} = grade!(suite_run)
      assert judged(clinic, suite_run)["grading"]["status"] == "retrying"

      designate_clinic!(clinic, FakeReqLLM)
      assert :ok = grade!(suite_run, attempt: 2)

      judged = judged(clinic, suite_run)
      asked = 8 * length(@cases)

      assert judged["grading"] == %{"status" => "graded", "judged" => asked, "judge_errors" => 0}
      assert judged["replies"]["unknown"] == 0
      assert judged["verdict"] in ["pass", "fail"]
      refute Enum.any?(judged["verdict_reasons"], &String.starts_with?(&1, "grading_"))

      for {_case_id, result} <- case_results(clinic, suite_run), score <- result.scores do
        assert score["status"] in ["compliant", "violating"]
        refute Map.has_key?(score, "fact_reason")
      end
    end
  end

  describe "outside the evaluation tenant" do
    test "a run in another tenant, or with no evaluation tenant designated, is not graded and reads unknown",
         %{clinic: clinic, suite: suite} do
      evaluation = AssistantFixtures.tenant!()
      designate!(evaluation.organization.unique_name, grading(FakeReqLLM))

      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      assert all_enqueued(worker: GradeWorker) == []
      assert FakeReqLLM.calls() == 0
      assert judgments(clinic) == []

      judged = suite_run.summary["judged"]

      assert judged["grading"] == %{"status" => "not_graded", "reason" => "not_evaluation_tenant"}
      assert judged["verdict"] == "unmeasured"
      assert judged["verdict_reasons"] == ["not_evaluation_tenant"]
      assert judged["replies"] == %{"compliant" => 0, "violating" => 0, "unknown" => 2}

      assert [_ | _] = statuses = statuses(clinic, suite_run)
      assert Enum.all?(statuses, &(&1 == {"unknown", "not_evaluation_tenant"}))

      # With none designated, nothing is graded anywhere: a second run of the suite.
      designate!(nil, grading(FakeReqLLM))

      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))

      assert all_enqueued(worker: GradeWorker) == []
      assert FakeReqLLM.calls() == 0
      assert judgments(clinic) == []

      assert suite_run.summary["judged"]["grading"] ==
               %{"status" => "not_graded", "reason" => "no_evaluation_tenant"}

      assert Enum.all?(statuses(clinic, suite_run), &(&1 == {"unknown", "no_evaluation_tenant"}))
    end

    test "a job for a tenant that is no longer the evaluation tenant grades nothing",
         %{clinic: clinic, suite: suite} do
      designate_clinic!(clinic)
      suite_run = clinic |> started!(suite) |> then(&finished!(clinic, &1))
      [job] = all_enqueued(worker: GradeWorker)

      designate!(nil, grading(FakeReqLLM))

      assert {:cancel, :no_evaluation_tenant} = perform_job(GradeWorker, job.args)
      assert FakeReqLLM.calls() == 0

      judged = Quality.get_suite_run!(suite_run.id, oban(clinic.tenant)).summary["judged"]
      assert judged["grading"]["reason"] == "no_evaluation_tenant"
      assert Enum.all?(statuses(clinic, suite_run), &(&1 == {"unknown", "no_evaluation_tenant"}))
    end
  end
end
