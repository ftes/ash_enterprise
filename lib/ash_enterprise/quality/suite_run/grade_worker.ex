defmodule AshEnterprise.Quality.SuiteRun.GradeWorker do
  @moduledoc """
  Grades the answers of a suite run that finished in the evaluation tenant
  (`AshEnterprise.Quality.Evaluation`), then records its judged scores again from the
  facts that grading admitted. `AshEnterprise.Quality.Changes.Finish` enqueues it, in
  the transaction that finishes the run, for a suite naming the judged scorer.

  Model-bound work, so it runs on `:system_one`, never in a read, a calculation or a
  policy check.

    1. **The tenant.** Its answers are graded only if the job's tenant is the
       evaluation tenant when the job runs. If the designation moved, nothing is graded:
       the scores are recorded unknown for that reason and the job is cancelled.
    2. **The instrument.** Its identity is read once (`Evaluation.instrument/0`). If it
       cannot be read nothing is judged, and the attempt fails (below).
    3. **Grade.** Each case's text answer goes through
       `AshEnterprise.Quality.Grader.grade/2`: judge, band and admit, as the `oban`
       system actor. A case with no text answer is not judged.
    4. **Record.** `record_judged` recomputes the scores and the report from the
       admitted facts, with the `"grading"` entry below. A model error admits nothing,
       so that pair stays unknown.

  ## The `"grading"` entry

  Every attempt records what it did through `record_judged`, so the report never says
  more than the job did:

  | `"status"` | When |
  |---|---|
  | `"pending"` | set by `finish`: no attempt has run |
  | `"graded"` | an attempt asked every pending pair and the judge answered each one |
  | `"retrying"` | an attempt failed and Oban will try again |
  | `"errored"` | the last attempt failed: nothing will try again |
  | `"not_graded"` | the tenant is not the evaluation tenant (the job is cancelled) |

  `"graded"` carries `"judged"` (the pairs judged this time) and `"judge_errors"` (0).
  `"retrying"` and `"errored"` carry `"reason"` (`"judge_errors"`,
  `"instrument_unavailable"` or `"exception"`), `"attempt"` and `"max_attempts"`, and,
  for judge errors, `"judged"` and `"judge_errors"`; an exception carries its module
  in `"error"`, never its message, which can hold the text it was about.

  An attempt fails by returning an error, so a retry asks the unanswered pairs again,
  or by raising: the raise is recorded, then raised again for Oban to retry or
  discard. Only `"graded"` can read as a pass: under any other status the report is
  `unmeasured` unless a decided violation fails it
  (`AshEnterprise.Quality.Evaluation.scores/3`). A job that never gets to record (its
  node died on the last attempt, or someone cancelled it before it ran) leaves the
  last status recorded, `"pending"` or `"retrying"`, which is never a pass either.

  Idempotent (iron law #07): only one job per suite run waits or runs at a time
  (`unique` on `suite_run_id`), and a pair with a current fact, or whose unchanged text
  was already judged and banded, is never judged again (`Grader.grade/2`), so a re-run
  records no second judgment. Its args are the suite run's id and tenant, string-keyed
  (#08, #09).
  """

  use Oban.Worker,
    queue: :system_one,
    max_attempts: 3,
    unique: [period: :infinity, keys: [:suite_run_id], states: :incomplete]

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality
  alias AshEnterprise.Quality.{AgentReply, Evaluation, Grader}

  @doc "The job args for `suite_run`."
  @spec args(map()) :: %{String.t() => Ash.UUID.t()}
  def args(suite_run),
    do: %{"suite_run_id" => suite_run.id, "tenant" => suite_run.organization_id}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"suite_run_id" => id, "tenant" => tenant}} = job) do
    with {:ok, suite_run} <- Quality.get_suite_run(id, actor: SystemActor.oban(), tenant: tenant) do
      try do
        run(suite_run, tenant, Evaluation.designation(tenant), job)
      rescue
        exception ->
          _recorded =
            record(
              suite_run,
              failed(job, "exception", %{"error" => inspect(exception.__struct__)}),
              tenant
            )

          reraise exception, __STACKTRACE__
      end
    end
  end

  defp run(suite_run, tenant, :evaluation_tenant, job),
    do: grade(suite_run, tenant, Evaluation.instrument(), job)

  defp run(suite_run, tenant, {:not_graded, reason}, _job),
    do: finish(record(suite_run, Evaluation.not_graded_entry(reason), tenant), {:cancel, reason})

  defp grade(suite_run, tenant, {:ok, instrument}, job) do
    entries =
      suite_run
      |> Evaluation.replies(Evaluation.suite(suite_run, tenant), tenant)
      |> Enum.filter(&match?(%AgentReply{}, &1))
      |> Grader.grade(
        [tenant: tenant, instrument: instrument, actor: SystemActor.oban()] ++
          Evaluation.grader_opts()
      )

    judged = Enum.count(entries, &(&1.result != {:skipped, :already_banded}))

    case Enum.count(entries, &is_nil(&1.observation_id)) do
      0 ->
        grading = %{"status" => "graded", "judged" => judged, "judge_errors" => 0}
        finish(record(suite_run, grading, tenant), :ok)

      errors ->
        grading = failed(job, "judge_errors", %{"judged" => judged, "judge_errors" => errors})

        suite_run
        |> record(grading, tenant)
        |> finish({:error, "#{errors} judge error(s): those pairs read unknown"})
    end
  end

  # The reason can carry the runtime's address; the job's error does not.
  defp grade(suite_run, tenant, {:error, _reason}, job) do
    suite_run
    |> record(failed(job, "instrument_unavailable"), tenant)
    |> finish({:error, :instrument_unavailable})
  end

  # A failed attempt: "retrying" while Oban will try again, "errored" on the last one.
  defp failed(%Oban.Job{attempt: attempt, max_attempts: max}, reason, extra \\ %{}) do
    Map.merge(extra, %{
      "status" => if(attempt >= max, do: "errored", else: "retrying"),
      "reason" => reason,
      "attempt" => attempt,
      "max_attempts" => max
    })
  end

  defp finish({:ok, _suite_run}, outcome), do: outcome
  defp finish({:error, _error} = error, _outcome), do: error

  defp record(suite_run, grading, tenant),
    do:
      Quality.record_suite_run_judged(suite_run, grading,
        actor: SystemActor.oban(),
        tenant: tenant
      )
end
