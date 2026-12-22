defmodule AshEnterprise.SystemOne do
  @moduledoc """
  The System One judgment ledger — the host side of `ash_judgments`
  (AST-88 host wiring).

  A model answer that is not recorded is a rumour, so every judged answer
  lands here as an append-only observation row: the package supplies the
  field contract and the replay-safe actions (`AshJudgments.Ledger.Fragment`,
  `AshJudgments.HumanVerdict.Fragment`), and this domain owns the persisted
  resources on the platform base — which is what makes a judgment auditable
  at all. AshEvents wraps create, update and destroy, never a generic action,
  so the audit rides the ledger's `:record` create: every observation and
  every erasure is an event in `AshEnterprise.Audit.EventLog`, attributed to
  its tenant and correlation group like every other platform write.

  The field/identity contract is the frozen v0 judgment record
  (`docs/rfc/judgment-record-v0.md`, §4–§5); endpoints and keys are never
  recorded (§9) — the model travels as the spec that was requested, and the
  instrument's identity is its digest.

  The ledger resource is registered with the package in `config/runtime.exs`
  (`config :ash_judgments, :ledger`), next to the instrument profiles and the
  residency policy — host configuration, never discovery.
  """

  use Ash.Domain, otp_app: :ash_enterprise, extensions: [AshAi, AshAgent.Effects.Domain]

  # Exposed to agents over `/mcp` (ADR 0061, S1-112). Each tool is a request: it records
  # an invocation of the governed target and changes nothing. Certifying and revoking
  # stay a person's act, a Judgment certifier's approval (or their own click on
  # `/app/judgments`), after which the target runs as the requester.
  #
  # Each result is an `AshEnterprise.Execution.InvocationRequest`, so MCP clients are
  # given its shape (ADR 0046).
  tools do
    tool :request_band_table_certification,
         AshEnterprise.SystemOne.CalibrationRun,
         :request_certification do
      output_schema? true
    end

    tool :request_band_table_revocation,
         AshEnterprise.SystemOne.BandTableCertification,
         :request_revocation do
      output_schema? true
    end
  end

  resources do
    resource AshEnterprise.SystemOne.Judgment do
      define :list_judgments, action: :read
    end

    resource AshEnterprise.SystemOne.HumanVerdict
    resource AshEnterprise.SystemOne.QuestionProposal
    resource AshEnterprise.SystemOne.DmnTableProposal
    resource AshEnterprise.SystemOne.LawDetectorOutcome
    resource AshEnterprise.SystemOne.LawProposal
    resource AshEnterprise.SystemOne.GateCallOutcome
    resource AshEnterprise.SystemOne.GateProposal

    resource AshEnterprise.SystemOne.InductionCheckpoint do
      define :induction_checkpoint_for_ref, action: :for_ref, args: [:space, :run_ref]
    end

    resource AshEnterprise.SystemOne.Banding do
      define :get_banding, action: :read, get_by: [:id], not_found_error?: false
    end

    resource AshEnterprise.SystemOne.EvidenceAssertion

    resource AshEnterprise.SystemOne.BandTableCertification do
      define :certifications_of_definition,
        action: :for_definition,
        args: [:definition_key, :definition_version, :content_hash]
    end

    resource AshEnterprise.SystemOne.Fact
    resource AshEnterprise.SystemOne.FactLineage
    resource AshEnterprise.SystemOne.CalibrationRun
    resource AshEnterprise.SystemOne.CalibrationSample
    resource AshEnterprise.SystemOne.FilterProposal
    resource AshEnterprise.SystemOne.FilterExecution
    resource AshEnterprise.SystemOne.StandingHead
    resource AshEnterprise.SystemOne.ShowcaseSubject

    resource AshEnterprise.SystemOne.InductionRefutation do
      define :record_induction_refutation, action: :record
      define :induction_refutations_for_space, action: :for_space, args: [:space]
    end

    # What a person reviews a finished walk on (ADR 0096).
    resource AshEnterprise.Induction.ReviewCase do
      define :review_queue, action: :queue
      define :most_informative_case, action: :most_informative
    end

    resource AshEnterprise.Induction.CandidateOutcome do
      define :candidate_outcomes, action: :matrix
    end

    resource AshEnterprise.Induction.Verdict do
      define :record_induction_verdict, action: :record
      define :list_induction_verdicts, action: :read
    end

    resource AshEnterprise.Induction.Rederivation do
      define :rederive_candidate, action: :rederive
      define :get_induction_rederivation, action: :read, get_by: [:id]
    end
  end

  @doc """
  The judge context this host threads into every judge action, carrying the
  platform's attribution through to the recorder (AC-4).

  The package's recorder (`AshJudgments.Ledger.Record`) reads two keys off
  the judge action's plain context map: `:tenant`, which becomes the ledger
  row's tenant (attribute multitenancy — `organization_id`), and
  `:correlation_id`, which is recorded on the row and groups it with every
  other write of the same operation. Neither travels on its own: the tenant
  lives on the action's struct, the correlation id in the process
  dictionary, and AshEvents' audit metadata alone cannot reconstruct a row
  that was written without them. So callers build the context HERE and only
  here:

      input
      |> Ash.run_action(
        actor: actor,
        context:
          AshEnterprise.SystemOne.judge_context(
            tenant: tenant,
            judgments: %{req_llm: req_llm, observation_id: observation_id}
          )
      )

  `lineage:` (a map or keyword with any of `run_id`, `step_id`,
  `tool_call_id`, `invocation_id`, `release_manifest`) is how an agent run
  hands its position to the ledger row; it is merged into `judgments`
  and recorded on the ledger row. An action an agent runs as a tool reads
  it from its action context with `AshAgent.Lineage.from_context/1`.

  `judged_state:` is the state the caller projected for the judge
  (`AshEnterprise.SystemOne.JudgedState.project/2`), and
  `judged_state_scope_id:` the judged record's own erasure scope, when it
  has one. They ride `judgments` to the ledger's `:record` create, which
  seals the state as the text the model judged
  (`AshEnterprise.SystemOne.Changes.SealJudgedState`); the recorder itself
  never reads them.

  An omitted correlation id falls back to the ambient one
  (`AshEnterprise.Platform.Correlation.id/0`), so a judge action invoked
  from a request, an Oban job or a test still lands in its operation's
  audit group.
  """
  @spec judge_context(keyword()) :: %{
          required(:tenant) => term(),
          required(:correlation_id) => Ash.UUID.t(),
          required(:judgments) => map()
        }
  def judge_context(opts) do
    %{
      tenant: Keyword.get(opts, :tenant),
      correlation_id:
        Keyword.get(opts, :correlation_id) || AshEnterprise.Platform.Correlation.id(),
      judgments:
        opts
        |> Keyword.get(:judgments, %{})
        |> Map.merge(lineage_keys(Keyword.get(opts, :lineage)))
        |> Map.merge(judged_state(opts))
    }
  end

  defp judged_state(opts) do
    case Keyword.fetch(opts, :judged_state) do
      {:ok, state} ->
        %{judged_state: state, judged_state_scope_id: Keyword.get(opts, :judged_state_scope_id)}

      :error ->
        %{}
    end
  end

  # The agent-run lineage (ADR 0055) rides the judgments map under the flat
  # keys `AshJudgments.Ledger.Record` reads (`AshJudgments.Lineage.keys/0`);
  # absent keys stay absent so a call outside an agent run records no
  # lineage and hashes as before.
  defp lineage_keys(lineage), do: AshJudgments.Lineage.take(lineage)
end
