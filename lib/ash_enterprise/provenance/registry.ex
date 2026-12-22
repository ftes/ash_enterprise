defmodule AshEnterprise.Provenance.Registry do
  @moduledoc """
  Which resource answers which address, and who answers first.

  The `<type>` token of an address (ADR 0078, section 1) is declared here,
  never derived from a module name, so renaming a module does not move an
  address: the token is part of a stable identity (every address and every
  trace reference that used it would break). Two tokens for one resource, or
  one token for two resources, fails compilation
  (`AshEnterprise.Provenance.Registry.Declaration`).

  ## Every resource is here, or left out with a reason

  The inventory is the model's own (`AshOntology.Overlay`), and a test holds these two
  lists to it: a new resource gets a token or a reason. Being registered gives nobody a
  right. It means an address can be asked about, and the walk then reads the record as
  the reader, through the resource's public primary read.

  That is only safe where the row policies decide who reads a row. So a resource is
  left out (`left_out/0`) when only a door asks for the grant to read it, when its rows are in no
  tenant and carry something of one, or when there is no row to read. `tenancy/1` says,
  for the few that are registered and in no tenant, why that is safe.

  The dispatch order (ADR 0078, section 4) is `explainers_for/2`: package
  explainers declared for the resource and field first, then the
  ontology-facade explainer for a resource that carries `AshStrangler.Facade`,
  then the derived-value explainer, the audit explainer and the record columns.
  Package explainers (judged facts, a person's folded MDM values, a match
  candidate's score, a task's planned schedule and a provider-written reference) are the `@package_explainers` list. A facade needs no entry of its own to be explained,
  only a type token in `@pairs`. The MDM records an explanation names (a
  statement and the source, landing and staged rows behind it) have tokens of
  their own, so an address the answer gives can be followed.
  """

  @pairs [
    {"task", AshEnterprise.Canonical.Task},
    {"person", AshEnterprise.Canonical.Person},
    {"account", AshEnterprise.Canonical.Account},
    {"credential", AshEnterprise.Credentialing.Credential},
    {"verifiable_credential", AshEnterprise.Credentialing.VerifiableCredential},
    {"audit_event", AshEnterprise.Audit.EventLog},
    {"person_erasure", AshEnterprise.Erasure.PersonErasure},
    {"dispatch", AshEnterprise.Bpmn.Dispatch},
    {"agent_start_grant", AshEnterprise.Security.AgentStartGrant},
    {"fact", AshEnterprise.SystemOne.Fact},
    {"attribute_assertion", AshEnterprise.Mdm.AttributeAssertion},
    {"source_object", AshEnterprise.Ingestion.SourceObject},
    {"source_record", AshEnterprise.Mdm.SourceRecord},
    {"staged_record", AshEnterprise.Mdm.StagedRecord},
    {"match_candidate", AshEnterprise.Mdm.MatchCandidate},
    {"calendar_event", AshEnterprise.Canonical.CalendarEvent},
    {"planning_run", AshEnterprise.Planning.Run},
    {"business_unit", AshEnterprise.Accounts.BusinessUnit},
    {"offboarding", AshEnterprise.Accounts.Offboarding},
    {"position", AshEnterprise.Accounts.Position},
    {"projected_user", AshEnterprise.Accounts.ProjectedUser},
    {"team", AshEnterprise.Accounts.Team},
    {"team_membership", AshEnterprise.Accounts.TeamMembership},
    {"agent_message", AshEnterprise.Agents.AgentMessage},
    {"agent_run", AshEnterprise.Agents.AgentRun},
    {"agent_session", AshEnterprise.Agents.AgentSession},
    {"morning_brief", AshEnterprise.Agents.MorningBrief},
    {"pinned_app", AshEnterprise.Assistant.PinnedApp},
    {"reply_draft", AshEnterprise.Assistant.ReplyDraft},
    {"assistant_thread", AshEnterprise.Assistant.Thread},
    {"assistant_turn", AshEnterprise.Assistant.Turn},
    {"archived_event", AshEnterprise.Audit.ArchivedEvent},
    {"saved_set", AshEnterprise.Explore.SavedSet},
    {"incident", AshEnterprise.Automation.Incident},
    {"occurrence", AshEnterprise.Automation.Occurrence},
    {"process_cursor", AshEnterprise.Bpmn.Cursor},
    {"process_definition", AshEnterprise.Bpmn.Definition},
    {"human_task", AshEnterprise.Bpmn.HumanTask},
    {"process_instance", AshEnterprise.Bpmn.Instance},
    {"process_event", AshEnterprise.Bpmn.ProcessEvent},
    {"process_redrive", AshEnterprise.Bpmn.Redrive},
    {"process_subscription", AshEnterprise.Bpmn.Subscription},
    {"task_candidate", AshEnterprise.Bpmn.TaskCandidate},
    {"process_timer", AshEnterprise.Bpmn.TimerJob},
    {"process_token", AshEnterprise.Bpmn.Token},
    {"business_event", AshEnterprise.BusinessEvents.Ledger},
    {"simulation_event", AshEnterprise.BusinessEvents.Ledger.SimulationEvent},
    {"commitment_scan", AshEnterprise.Canonical.CommitmentScan},
    {"conversation", AshEnterprise.Canonical.Conversation},
    {"conversation_participant", AshEnterprise.Canonical.ConversationParticipant},
    {"event_attendee", AshEnterprise.Canonical.EventAttendee},
    {"message", AshEnterprise.Canonical.Message},
    {"project", AshEnterprise.Canonical.Project},
    {"compliance_policy", AshEnterprise.Compliance.Policy},
    {"rule_trial", AshEnterprise.Compliance.RuleTrial},
    {"rule_trial_acknowledgement", AshEnterprise.Compliance.RuleTrialAcknowledgement},
    {"rule_trial_flip", AshEnterprise.Compliance.RuleTrialFlip},
    {"clinic", AshEnterprise.Credentialing.Clinic},
    {"clinician", AshEnterprise.Credentialing.Clinician},
    {"document_delivery", AshEnterprise.Credentialing.DocumentEvent},
    {"licence_document", AshEnterprise.Credentialing.LicenceDocument},
    {"decision_definition", AshEnterprise.Decisions.Definition},
    {"evaluation", AshEnterprise.Decisions.Evaluation},
    {"paper_answer", AshEnterprise.Documents.PaperAnswer},
    {"paper_binding", AshEnterprise.Documents.PaperBinding},
    {"paper_clause", AshEnterprise.Documents.PaperClause},
    {"paper_draft", AshEnterprise.Documents.PaperDraft},
    {"paper_run", AshEnterprise.Documents.PaperRun},
    {"agent_version", AshEnterprise.Execution.AgentVersion},
    {"criterion_review", AshEnterprise.Execution.CriterionReview},
    {"intervention", AshEnterprise.Execution.Intervention},
    {"invocation", AshEnterprise.Execution.Invocation},
    {"mission", AshEnterprise.Execution.Mission},
    {"release_manifest", AshEnterprise.Execution.ReleaseManifest},
    {"run", AshEnterprise.Execution.Run},
    {"run_finished", AshEnterprise.Execution.RunFinished},
    {"step", AshEnterprise.Execution.Step},
    {"flag", AshEnterprise.Flags.Flag},
    {"forecast_review", AshEnterprise.Forecast.ForecastReview},
    {"forecast_run", AshEnterprise.Forecast.ForecastRun},
    {"forecast_spec", AshEnterprise.Forecast.ForecastSpec},
    {"calendar_sync_cursor", AshEnterprise.Integration.Calendar.SyncCursor},
    {"gmail_sync_state", AshEnterprise.Integration.Gmail.SyncState},
    {"linked_account", AshEnterprise.Integration.LinkedAccount},
    {"webhook_delivery", AshEnterprise.Integration.Outbound.Delivery},
    {"webhook_endpoint", AshEnterprise.Integration.Outbound.Endpoint},
    {"operated_run", AshEnterprise.Journeys.OperatedRun},
    {"legacy_user", AshEnterprise.Legacy.User},
    {"dependency", AshEnterprise.Licences.Dependency},
    {"lineage_job", AshEnterprise.Lineage.Job},
    {"lineage_job_run", AshEnterprise.Lineage.JobRun},
    {"lineage_run", AshEnterprise.Lineage.Run},
    {"import_batch", AshEnterprise.Mdm.ImportBatch},
    {"import_row_refusal", AshEnterprise.Mdm.ImportRowRefusal},
    {"schema_mapping", AshEnterprise.Mdm.Mapping},
    {"schema_mapping_proposal", AshEnterprise.Mdm.MappingProposal},
    {"match_rule_proposal", AshEnterprise.Mdm.MatchRuleProposal},
    {"match_rule_set", AshEnterprise.Mdm.MatchRuleSet},
    {"source_identity", AshEnterprise.Mdm.SourceIdentity},
    {"planning_binding", AshEnterprise.Planning.Binding},
    {"planning_candidate", AshEnterprise.Planning.Candidate},
    {"planning_check_result", AshEnterprise.Planning.CheckResult},
    {"planning_model_version", AshEnterprise.Planning.ModelVersion},
    {"process_binding", AshEnterprise.Process.Binding},
    {"task_notice", AshEnterprise.Process.TaskNotice},
    {"case_result", AshEnterprise.Quality.CaseResult},
    {"certification_candidate", AshEnterprise.Quality.CertificationCandidate},
    {"certification_review_item", AshEnterprise.Quality.CertificationReviewItem},
    {"certification_signature", AshEnterprise.Quality.CertificationSignature},
    {"certification_waiver", AshEnterprise.Quality.CertificationWaiver},
    {"journey_run", AshEnterprise.Quality.JourneyRun},
    {"quality_suite", AshEnterprise.Quality.Suite},
    {"quality_suite_run", AshEnterprise.Quality.SuiteRun},
    {"currency", AshEnterprise.Reference.Currency},
    {"language_locale", AshEnterprise.Reference.LanguageLocale},
    {"time_zone_definition", AshEnterprise.Reference.TimeZoneDefinition},
    {"access_grant", AshEnterprise.Security.AccessGrant},
    {"access_request", AshEnterprise.Security.AccessRequest},
    {"automation_role", AshEnterprise.Security.AutomationRole},
    {"privilege", AshEnterprise.Security.Privilege},
    {"role", AshEnterprise.Security.Role},
    {"role_privilege", AshEnterprise.Security.RolePrivilege},
    {"team_role", AshEnterprise.Security.TeamRole},
    {"user_role", AshEnterprise.Security.UserRole},
    {"signature_completion", AshEnterprise.Signatures.Completion},
    {"signature_request", AshEnterprise.Signatures.Request},
    {"signature_request_document", AshEnterprise.Signatures.RequestDocument},
    {"signer", AshEnterprise.Signatures.Signer},
    {"signer_event", AshEnterprise.Signatures.SignerEvent},
    {"band_table_certification", AshEnterprise.SystemOne.BandTableCertification},
    {"banding", AshEnterprise.SystemOne.Banding},
    {"calibration_run", AshEnterprise.SystemOne.CalibrationRun},
    {"calibration_sample", AshEnterprise.SystemOne.CalibrationSample},
    {"dmn_table_proposal", AshEnterprise.SystemOne.DmnTableProposal},
    {"evidence_assertion", AshEnterprise.SystemOne.EvidenceAssertion},
    {"filter_execution", AshEnterprise.SystemOne.FilterExecution},
    {"filter_proposal", AshEnterprise.SystemOne.FilterProposal},
    {"gate_call_outcome", AshEnterprise.SystemOne.GateCallOutcome},
    {"gate_proposal", AshEnterprise.SystemOne.GateProposal},
    {"human_verdict", AshEnterprise.SystemOne.HumanVerdict},
    {"induction_checkpoint", AshEnterprise.SystemOne.InductionCheckpoint},
    {"induction_rederivation", AshEnterprise.Induction.Rederivation},
    {"induction_refutation", AshEnterprise.SystemOne.InductionRefutation},
    {"judgment", AshEnterprise.SystemOne.Judgment},
    {"law_detector_outcome", AshEnterprise.SystemOne.LawDetectorOutcome},
    {"law_proposal", AshEnterprise.SystemOne.LawProposal},
    {"question_proposal", AshEnterprise.SystemOne.QuestionProposal}
  ]

  # Who may not be asked about, and why. The walk refuses an address for any of these
  # the way it refuses a token nobody declared.
  @left_out [
    {"No grant on the row: its policy says whose it is, and only a door asks who may look (ADR 0035).",
     [
       AshCompliance.Resources.Catalog,
       AshCompliance.Resources.CatalogVersion,
       AshCompliance.Resources.ComplianceEvaluation,
       AshCompliance.Resources.Control,
       AshCompliance.Resources.ControlMapping,
       AshCompliance.Resources.ControlRevision,
       AshCompliance.Resources.EvidenceArtifact,
       AshCompliance.Resources.Finding,
       AshCompliance.Resources.PolicyBundle,
       AshCompliance.Resources.PolicyOverride,
       AshCompliance.Resources.Profile,
       AshCompliance.Resources.ProfileRevision,
       AshCompliance.Resources.RuleSetRevision,
       AshCompliance.Resources.TenantPolicySet
     ]},
    {"No row policies: a table read through another resource, or the event projections' own bookkeeping.",
     [
       AshEnterprise.Legacy.Twins.Companies,
       AshEnterprise.Legacy.Twins.Users,
       AshEvents.Projections.Checkpoint,
       AshEvents.Projections.DeadLetter,
       AshEvents.Projections.Registry
     ]},
    {"In no tenant: a grant on it reaches every tenant's rows, and a row does not say whose it is.",
     [
       AshEnterprise.AI.ModelCall,
       AshEnterprise.Accounts.SignInLockout,
       AshEnterprise.Audit.ArchiveRun,
       AshEnterprise.Audit.ArchivedEvidence,
       AshEnterprise.Audit.ExportCursor,
       AshEnterprise.Erasure.Scope,
       AshEnterprise.Integration.Operations.Delivery,
       AshEnterprise.Integration.ProjectionCursor,
       AshEnterprise.Integration.Slack.ConversationCursor,
       AshEnterprise.Integration.Slack.KnownMember,
       AshEnterprise.Security.AuthenticationEvent,
       AshEnterprise.Security.BreakGlassSession,
       AshEnterprise.SystemOne.StandingHead
     ]},
    {"In no tenant: its own policy keeps it to the reader's, but no explainer answers for it.",
     [
       AshEnterprise.Accounts.Organization,
       AshEnterprise.Accounts.User,
       AshEnterprise.Compliance.EventLog
     ]},
    {"A record of an agent's own work in its workspace: sealed, written by machinery and read through the run, so no lookup of an address explains it to a model.",
     [
       AshEnterprise.Execution.Checkpoint,
       AshEnterprise.Execution.FilePatch,
       AshEnterprise.Execution.Objection,
       AshEnterprise.Execution.ToolCall,
       AshEnterprise.Execution.Workspace
     ]},
    {"For people only: an address can be asked about by an agent's lookup, and no model is given a comment.",
     [
       AshEnterprise.Execution.Comment
     ]},
    {"For people only: nothing that runs reads a verdict on a searched candidate (ADR 0096).",
     [
       AshEnterprise.Induction.Verdict
     ]},
    {"A credential, in no tenant: nothing about it is explained to anyone.",
     [
       AshEnterprise.Accounts.ApiKey,
       AshEnterprise.Accounts.Token,
       AshEnterprise.Accounts.UserIdentity
     ]},
    {"No stored row: it is computed for one request, or only runs actions, so an id names nothing.",
     [
       AshEnterprise.AI.ModelProfile,
       AshEnterprise.AI.RequestClassifier,
       AshEnterprise.Accounts.PlacementUnit,
       AshEnterprise.Agents.Console,
       AshEnterprise.Agents.ToolCall,
       AshEnterprise.Execution.WorkspaceTools,
       AshEnterprise.Assistant.Compose,
       AshEnterprise.Assistant.Lookup.Account,
       AshEnterprise.Assistant.Lookup.ActivityCount,
       AshEnterprise.Assistant.Lookup.Approval,
       AshEnterprise.Assistant.Lookup.Brief,
       AshEnterprise.Assistant.Lookup.CalendarEvent,
       AshEnterprise.Assistant.Lookup.Conversation,
       AshEnterprise.Assistant.Lookup.Duplicate,
       AshEnterprise.Assistant.Lookup.MeetingPrep,
       AshEnterprise.Assistant.Lookup.Message,
       AshEnterprise.Assistant.Lookup.Person,
       AshEnterprise.Assistant.Lookup.StalledReview,
       AshEnterprise.Assistant.Lookup.Task,
       AshEnterprise.Assistant.Lookup.WorkEntry,
       AshEnterprise.Attention.Item,
       AshEnterprise.Attention.Proposal,
       AshEnterprise.Audit.Package,
       AshEnterprise.Compliance.GithubApi,
       AshEnterprise.Credentialing.RegistryApi,
       AshEnterprise.Documents.PaperQuestion,
       AshEnterprise.Erasure.Key,
       AshEnterprise.Execution.Entry,
       AshEnterprise.Execution.HumanInput,
       AshEnterprise.Execution.MissionCriterion,
       AshEnterprise.Execution.MissionEvent,
       AshEnterprise.Execution.MissionReading,
       AshEnterprise.Execution.StartProcess,
       AshEnterprise.Explore.Type,
       AshEnterprise.Exports.Export,
       AshEnterprise.Forecast.CaseForecast,
       AshEnterprise.Forecast.TrackRecord,
       AshEnterprise.Induction.CandidateOutcome,
       AshEnterprise.Induction.ReviewCase,
       AshEnterprise.Integration.Calendar.Sync,
       AshEnterprise.Integration.Gmail,
       AshEnterprise.Integration.GoogleCalendar,
       AshEnterprise.Integration.GoogleSheets,
       AshEnterprise.Integration.Outbound.Receiver,
       AshEnterprise.Integration.Slack,
       AshEnterprise.Integration.Slack.Sync,
       AshEnterprise.Journeys.JourneyGuide,
       AshEnterprise.Lineage.Window,
       AshEnterprise.Mdm.Egress,
       AshEnterprise.Provenance.Explanation,
       AshEnterprise.Quality.AgentReply,
       AshEnterprise.Quality.ToolCall,
       AshEnterprise.SystemOne.FactLineage,
       AshEnterprise.SystemOne.ShowcaseSubject
     ]}
  ]

  # Registered, and scoped to no tenant (see `tenancy/1`).
  @untenanted %{
    AshEnterprise.Quality.JourneyRun => :shared,
    AshEnterprise.Reference.LanguageLocale => :shared,
    AshEnterprise.Reference.TimeZoneDefinition => :shared,
    AshEnterprise.Security.Privilege => :shared,
    AshEnterprise.Ingestion.SourceObject => :operator,
    AshEnterprise.Mdm.SourceRecord => :operator,
    AshEnterprise.SystemOne.Fact => :proved
  }

  # One token for two resources would answer one address two ways; two tokens
  # for one resource would make its past addresses dangle. Both are compile
  # errors: a declaration conflict, not a runtime discovery.
  AshEnterprise.Provenance.Registry.Declaration.check!(@pairs, @left_out)

  @tokens Map.new(@pairs)
  @resources Map.new(@pairs, fn {token, resource} -> {resource, token} end)

  # Package explainers declared for a resource and field (decisions still to
  # come). Each entry is `{resource, field, module}` and runs before the generic
  # explainers.
  @package_explainers [
    {AshEnterprise.SystemOne.Fact, :value, AshEnterprise.Provenance.Explainers.JudgedFact},
    {AshEnterprise.Canonical.Person, :name, AshEnterprise.Provenance.Explainers.GoldenValue},
    {AshEnterprise.Canonical.Person, :email, AshEnterprise.Provenance.Explainers.GoldenValue},
    {AshEnterprise.Mdm.MatchCandidate, :score, AshEnterprise.Provenance.Explainers.MatchScore},
    {AshEnterprise.Canonical.Task, :scheduled_start_at,
     AshEnterprise.Provenance.Explainers.PlannedSchedule},
    {AshEnterprise.Canonical.Task, :scheduled_end_at,
     AshEnterprise.Provenance.Explainers.PlannedSchedule},
    {AshEnterprise.Credentialing.Credential, :registry_reference,
     AshEnterprise.Provenance.Explainers.ProviderWrite}
  ]

  @doc "The resource a type token addresses."
  @spec resource(String.t()) :: {:ok, Ash.Resource.t()} | :error
  def resource(token), do: Map.fetch(@tokens, token)

  @doc "The type token a resource is addressed by."
  @spec token(Ash.Resource.t()) :: {:ok, String.t()} | :error
  def token(resource), do: Map.fetch(@resources, resource)

  @doc "Every resource an address can name."
  @spec resources() :: [Ash.Resource.t()]
  def resources, do: Enum.map(@pairs, &elem(&1, 1))

  @doc "The resources no address can name, by the reason."
  @spec left_out() :: [{String.t(), [Ash.Resource.t()]}]
  def left_out, do: @left_out

  @typedoc """
  What keeps one tenant's rows from another's reader:

    * `:tenant`: the resource is scoped to a tenant, and every read is made in the
      reader's. A facade reads its source, which is.
    * `:shared`: the rows describe the software or the world and are the same for every
      tenant.
    * `:operator`: only the platform operator or the machinery can hold a grant on it,
      and theirs is across tenants.
    * `:proved`: the row is in no tenant and what it names is; it is found only when that
      is in the reader's (`AshEnterprise.Provenance.Tenancy`).
    * `:unknown`: nobody said, so nothing is found.
  """
  @type tenancy :: :tenant | :shared | :operator | :proved | :unknown

  @doc "What keeps another tenant's rows of `resource` from a reader."
  @spec tenancy(Ash.Resource.t()) :: tenancy()
  def tenancy(resource) do
    cond do
      Ash.Resource.Info.multitenancy_strategy(resource) -> :tenant
      source = AshStrangler.Facade.Info.source(resource) -> tenancy(source)
      true -> Map.get(@untenanted, resource, :unknown)
    end
  end

  @doc """
  The explainers that may answer for `field` of `resource`, in dispatch order.
  The first that does not pass answers (ADR 0078, section 4).
  """
  @spec explainers_for(Ash.Resource.t(), atom() | nil) :: [module()]
  def explainers_for(resource, field) do
    package =
      for {res, fld, mod} <- @package_explainers, res == resource, fld == field do
        mod
      end

    package ++
      facade(resource) ++
      [
        AshEnterprise.Provenance.Explainers.Derived,
        AshEnterprise.Provenance.Explainers.Audit,
        AshEnterprise.Provenance.Explainers.RecordColumns
      ]
  end

  # The facade explainer answers for any resource that has a source, so a
  # facade is found by what it is and never listed one by one.
  defp facade(resource) do
    if AshStrangler.Facade.Info.source(resource),
      do: [AshEnterprise.Provenance.Explainers.Facade],
      else: []
  end
end
