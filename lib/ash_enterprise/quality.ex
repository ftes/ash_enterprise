defmodule AshEnterprise.Quality do
  @moduledoc """
  Agent quality (ADR 0058): what an agent's output is graded against.

  It holds the subject the judgment families grade an agent reply as
  (S1-91), and what grades it and reads the grades:

    * `AshEnterprise.Quality.AgentReply`: one assistant answer, read from
      an `AshEnterprise.Assistant.Turn` or an agent run's answer as the actor and
      never stored. The
      eight `agent_reply_style` questions are declared on it.
    * `AshEnterprise.Quality.Projections.ReplyText`: what those questions
      see, the reply text and nothing else.
    * `AshEnterprise.Quality.Questions`: the questions as data, and which of
      them are asked of a given reply.
    * `AshEnterprise.Quality.Grader`: judges, bands and admits evaluation
      replies against those questions (S1-93).
    * `AshEnterprise.Quality.Evaluation`: the one evaluation tenant, the only
      tenant whose suite runs' answers are graded.
    * `AshEnterprise.Quality.Gate`: what the admitted facts say about a set
      of replies, as a three-state report and a verdict (S1-94).
    * `AshEnterprise.Quality.Changes.AdmitReplyVerdict`: a person's verdict
      on a review-banded reply, recorded on the verdicts surface
      (`/app/judgments`), admitted as the reply's fact at person grade, so
      the gate reads it `in` or `out` (S1-96).

  And the pre-flight gate's System One rung (AST-79):

    * `AshEnterprise.Quality.ToolCall`: a tool call a coding agent is about
      to make, never stored, with the two `agent_gate_*` questions.
    * `AshEnterprise.Quality.ToolCalls`: asks them about a call the gate's
      rules deferred and bands the answers; `ToolCalls.Rung` is the gate's
      rung (`config :ash_agent_tools, :gate, system_one: ...`).

  And the suites an agent is evaluated on (AGT-43):

    * `AshEnterprise.Quality.Suite`: versioned cases in Inspect's `Sample` shape, with
      fixtures and deterministic assertions, frozen at publish.
    * `AshEnterprise.Quality.SuiteRun`: one run of a suite against an agent's latest
      published version. Each case is an eval-mode mission (ADR 0089): its assertions are
      the mission's criteria, and its agent run (`mode: :eval`, or `:shadow`) works under
      it, executing as the `evaluator` automation principal, whose tool calls are answered
      from the case's fixtures and never run: evaluation causes no effects.
      `:adhoc` is prompt experimentation: the same cases against a draft or published
      version named by the person, with provenance and cost labelled in the summary
      (`AshEnterprise.Quality.Provenance`); it can never satisfy a release gate.
    * `AshEnterprise.Quality.CaseResult`: what each case scored: its criteria's verdicts,
      decided by `ash_acceptance` over the run (`AshEnterprise.Quality.Criteria`), and the
      case's check (ADR 0079).
    * `AshEnterprise.Quality.Comparison`: a suite's runs side by side, candidate by
      candidate, with safety apart from quality (`compare_suite_runs`).

  And the journey runs a browser runner recorded (JRN-88):

    * `AshEnterprise.Quality.JourneyRun`: one kept run of a journey in a locale, whether
      it is evidence, and the digests of its manifest and figures
      (`AshEnterprise.Journeys.RunStore`).

  And certifying a release from those runs (JRN-91, `AshEnterprise.Quality.Certification`):

    * `AshEnterprise.Quality.CertificationCandidate`: the candidate a certifying run
      compiled for one source tree (`AshAcceptance.Candidate`), where its certification
      stands, its in-toto statement once signed, and the release gate a deploy asks.
    * `AshEnterprise.Quality.CertificationReviewItem`: each model answer no certified band
      admitted, and the QA decision on it.
    * `AshEnterprise.Quality.CertificationWaiver`: a QA waiver of an insufficient
      criterion, with its written reason.
    * `AshEnterprise.Quality.CertificationSignature`: one of the two QA signatures.

  Facts about a reply live in `AshEnterprise.SystemOne.Fact`, keyed by
  `subject_term/1` and carrying `digest/1`, as the facts about a code unit
  do (`AshEnterprise.Standards`).
  """

  use Ash.Domain, otp_app: :ash_enterprise

  alias AshEnterprise.Quality.Projections.ReplyText
  alias AshEnterprise.SystemOne.JudgedState

  resources do
    resource AshEnterprise.Quality.AgentReply do
      define :reply_from_turn, action: :from_turn, args: [:turn_id], get?: true
      define :reply_from_run, action: :from_run, args: [:agent_run_id], get?: true
    end

    resource AshEnterprise.Quality.ToolCall

    resource AshEnterprise.Quality.Suite do
      define :create_suite_draft, action: :create_draft, args: [:key]
      define :add_suite_case, action: :add_case, args: [:case]
      define :save_result_as_suite_case, action: :add_case, args: [:result_id, :case_id]
      define :import_suite_samples, action: :import_samples, args: [:jsonl]
      define :import_suite_promptfoo, action: :import_promptfoo, args: [:yaml]
      define :publish_suite, action: :publish
      define :retire_suite, action: :retire
      define :get_suite, action: :read, get_by: [:id]
      define :latest_published_suite, action: :latest_published, args: [:key]
      define :list_suites, action: :read
    end

    resource AshEnterprise.Quality.SuiteRun do
      define :start_suite_run, action: :start, args: [:suite_id, :agent_key]
      define :import_eval_log, action: :import_eval_log, args: [:suite_id, :agent_key, :log]
      define :finish_suite_run, action: :finish
      define :record_suite_run_judged, action: :record_judged, args: [:grading]
      define :get_suite_run, action: :read, get_by: [:id]
      define :list_suite_runs, action: :read
      define :compare_suite_runs, action: :compare, args: [:suite_id]
    end

    resource AshEnterprise.Quality.CaseResult do
      define :list_case_results, action: :read
      define :record_case_result_scores, action: :record_scores, args: [:scores]
    end

    resource AshEnterprise.Quality.JourneyRun do
      define :list_journey_runs, action: :read
    end

    resource AshEnterprise.Quality.CertificationCandidate do
      define :ingest_certification_candidate, action: :ingest, args: [:candidate, :author_id]
      define :get_certification_candidate, action: :read, get_by: [:id]
      define :list_certification_candidates, action: :read
      define :revoke_certification, action: :revoke, args: [:reason]
      define :release_gate, action: :release_gate, args: [:tree_commit]
      define :export_certification_statement, action: :export_statement, args: [:record_id]
    end

    resource AshEnterprise.Quality.CertificationReviewItem do
      define :list_certification_review_items, action: :read
      define :certification_review_queue, action: :review_queue
      define :admit_review_item, action: :admit
      define :reject_review_item, action: :reject
      define :cannot_tell_review_item, action: :cannot_tell
    end

    resource AshEnterprise.Quality.CertificationWaiver do
      define :waive_criterion, action: :waive, args: [:candidate_id, :criterion, :reason]
      define :list_certification_waivers, action: :read
    end

    resource AshEnterprise.Quality.CertificationSignature do
      define :sign_certification, action: :sign, args: [:candidate_id]
      define :list_certification_signatures, action: :read
    end
  end

  @subject_type "AshEnterprise.Quality.AgentReply"

  @doc "The subject type every agent-reply fact is written and read under."
  @spec subject_type() :: String.t()
  def subject_type, do: @subject_type

  @doc """
  The composite subject term the facts table stores for a reply:
  `%{"type" => "AshEnterprise.Quality.AgentReply", "id" => id}`.
  """
  @spec subject_term(map()) :: %{String.t() => String.t()}
  def subject_term(%{id: id}) when is_binary(id), do: %{"type" => @subject_type, "id" => id}

  @doc """
  The reply's state digest: the digest of what `ReplyText` shows the
  model, which is what the judge records as a judgment's `state_digest`.
  Equal for equal text after `normalise_text/1`.
  """
  @spec digest(map()) :: String.t()
  def digest(reply), do: reply |> ReplyText.state() |> JudgedState.digest()

  @doc """
  The `:current_digests` map `AshJudgments.Query` takes:
  `%{subject_term => digest}`.
  """
  @spec current_digests([map()]) :: %{map() => String.t()}
  def current_digests(replies), do: Map.new(replies, &{subject_term(&1), digest(&1)})

  @doc """
  Reply text as it is judged and digested: line endings as LF, and the
  text trimmed. A missing text is the empty string.
  """
  @spec normalise_text(String.t() | nil) :: String.t()
  def normalise_text(nil), do: ""

  def normalise_text(text) when is_binary(text),
    do: text |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> String.trim()
end
