# The Elixir half of scripts/planning-demo.sh: fills the demo tenant a second time to prove the
# seed is idempotent, then walks the planning demo steps through the application's own code
# interfaces, each as the person the step names. Run by the shell script (`mix run`), never on
# its own: it reads the instance's database from DB_NAME, PGHOST and PGPORT, and the model
# directory from PLANNING_MODEL_DIR.
#
# Every check raises with what it expected and what it saw, so a broken step stops the run.

defmodule PlanningDemo do
  @moduledoc false

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.DemoData
  alias AshEnterprise.Platform.DemoTenant
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Provenance
  alias AshEnterprise.Security.ActorContext

  @preview [:preview_status, :preview_schedules, :preview_unschedules]

  def run do
    organization = DemoTenant.find() || raise "the demo tenant is not provisioned"
    tenant = organization.id

    admin =
      AshEnterprise.Accounts.User
      |> Ash.Query.filter(email == ^DemoTenant.admin_email())
      |> Ash.read_one!(authorize?: false)

    handles = idempotent!(tenant, admin)

    people = %{
      planner: DemoData.actor!(DemoData.planner_email(), tenant),
      late: DemoData.actor!(DemoData.late_planner_email(), tenant),
      outsider: DemoData.actor!(DemoData.outsider_email(), tenant)
    }

    preview_counts!(people, tenant, handles)
    stale_refusal!(people, tenant, handles)
    why_to_snapshot_inputs!(people, tenant, handles)
    why_names_the_outbound_call!(people, tenant, admin)
  end

  # --- steps ---------------------------------------------------------------------------------

  # The seed finds each row before it makes it: a second fill returns the same rows and writes
  # nothing, in the audit log or in the planning tables.
  defp idempotent!(tenant, admin) do
    first = DemoData.populate(tenant, admin)
    expect!(is_map(first), "the seed ran (PLANNING_MODEL_DIR is set)", :a_map, first)
    before = {event_count(tenant), table_counts(tenant)}
    second = DemoData.populate(tenant, admin)

    expect!(second == first, "a second fill returns the same rows", first, second)

    expect!(
      before == {event_count(tenant), table_counts(tenant)},
      "a second fill writes nothing",
      before,
      {event_count(tenant), table_counts(tenant)}
    )

    pass("seed: a second fill finds every row and writes nothing")
    first
  end

  # Demo step 1: a candidate waiting for its owner says what applying it would write, without
  # writing it; nobody else sees it.
  defp preview_counts!(people, tenant, handles) do
    candidate = candidate!(people.planner, tenant, handles.planner_candidate)

    expect!(
      preview(candidate) == %{
        preview_status: :ready,
        preview_schedules: 2,
        preview_unschedules: 0
      },
      "the owner's preview counts what the apply would write",
      %{preview_status: :ready, preview_schedules: 2, preview_unschedules: 0},
      preview(candidate)
    )

    expect!(
      scheduled(people.planner, tenant) == 0,
      "the preview writes nothing",
      0,
      scheduled(people.planner, tenant)
    )

    expect!(
      Planning.list_planning_candidates!(actor: people.outsider, tenant: tenant, load: @preview) ==
        [],
      "a person with no grant sees no candidate and no preview",
      [],
      :some
    )

    pass(
      "preview: the owner's candidate would schedule 2 and unschedule 0, writes nothing; the outsider sees none"
    )
  end

  # Demo step 2: a source that moved after the snapshot is a stale plan: no counts, the apply
  # refused, the candidate settled as stale and rejected, nothing written.
  defp stale_refusal!(people, tenant, handles) do
    opts = [actor: people.late, tenant: tenant]
    candidate = candidate!(people.late, tenant, handles.late_candidate)

    expect!(
      preview(candidate).preview_status == :ready,
      "the candidate is current before anything moves",
      :ready,
      preview(candidate)
    )

    task = Task |> Ash.Query.filter(title == "Prepare the audit pack") |> Ash.read_one!(opts)
    Task.set_estimate_mine!(task.id, 120, opts)

    moved = candidate!(people.late, tenant, handles.late_candidate)

    expect!(
      preview(moved) == %{
        preview_status: :stale,
        preview_schedules: nil,
        preview_unschedules: nil
      },
      "after a source moves the preview reads stale, with no counts (nil, not 0)",
      :stale,
      preview(moved)
    )

    approved = Planning.approve_planning_candidate!(moved, %{}, opts)
    {:error, _} = Planning.apply_planning_candidate(approved, %{}, opts)
    settled = candidate!(people.late, tenant, handles.late_candidate)

    expect!(
      {settled.freshness, settled.disposition} == {:stale, :rejected},
      "the refused apply settles the candidate",
      {:stale, :rejected},
      {settled.freshness, settled.disposition}
    )

    expect!(
      scheduled(people.late, tenant) == 0,
      "a refused apply writes nothing",
      0,
      scheduled(people.late, tenant)
    )

    pass(
      "stale refusal: a moved source is refused, the candidate is stale and rejected, nothing is written"
    )
  end

  # Demo step 3: an applied plan's times carry the candidate, the snapshot and the execution
  # context, and the explanation reaches the snapshot's inputs; a person who cannot read the
  # plan learns nothing of it.
  defp why_to_snapshot_inputs!(people, tenant, handles) do
    opts = [actor: people.planner, tenant: tenant]
    candidate = candidate!(people.planner, tenant, handles.planner_candidate)

    candidate
    |> then(&Planning.approve_planning_candidate!(&1, %{}, opts))
    |> then(&Planning.apply_planning_candidate!(&1, %{}, opts))

    tasks = Task |> Ash.Query.filter(not is_nil(scheduled_start_at)) |> Ash.read!(opts)
    expect!(length(tasks) == 2, "the apply scheduled both tasks", 2, length(tasks))

    for task <- tasks do
      expect!(
        task.planning_candidate_id == candidate.id,
        "the task carries its candidate",
        candidate.id,
        task.planning_candidate_id
      )

      expect!(
        is_binary(task.planning_snapshot_digest),
        "the task carries the snapshot digest",
        :a_digest,
        task.planning_snapshot_digest
      )

      expect!(
        task.planning_execution_context == :live,
        "the task carries its execution context",
        :live,
        task.planning_execution_context
      )
    end

    [task | _] = tasks

    {:ok, %{explanation: explanation}} =
      explain(people.planner, tenant, task.id, "scheduled_start_at")

    steps =
      Enum.filter(
        explanation.steps,
        &(is_binary(&1.activity) and String.starts_with?(&1.activity, "planning_candidate:"))
      )

    [generated | used] = steps

    expect!(
      generated.relation == :was_generated_by,
      "the first step is the candidate's apply",
      :was_generated_by,
      generated.relation
    )

    expect!(
      generated.activity == "planning_candidate:#{candidate.id}",
      "it names the candidate",
      candidate.id,
      generated.activity
    )

    expect!(
      generated.execution_context == :live,
      "it names the execution context",
      :live,
      generated.execution_context
    )

    expect!(
      match?(%AshProvenance.Plan{key: "demo_personal_week"}, generated.plan),
      "it names the model plan",
      "demo_personal_week",
      generated.plan
    )

    expect!(
      Enum.any?(
        explanation.steps,
        &(&1.relation == :was_derived_from and &1.antecedent.type == "planning_run")
      ),
      "the value is derived from the run's snapshot",
      :a_run_step,
      explanation.steps
    )

    refs = for %{relation: :used, entity: ref} <- used, do: {ref.resource, ref.id}

    expect!(
      Enum.sort(refs) == Enum.sort(Enum.map(tasks, &{"task", &1.id})),
      "one used step per snapshot input",
      Enum.map(tasks, &{"task", &1.id}),
      refs
    )

    for %{relation: :used, entity: ref} <- used do
      expect!(
        is_integer(ref.version_number) and not is_nil(ref.as_of),
        "an input is a reference: a version at the knowledge cutoff",
        :a_reference,
        ref
      )
    end

    result = explain(people.outsider, tenant, task.id, "scheduled_start_at")

    expect!(
      match?({:error, %Ash.Error.Invalid{}}, result),
      "a person who cannot read the task finds it not found",
      :error,
      result
    )

    refute!(
      inspect(result) =~ candidate.id or inspect(result) =~ task.planning_snapshot_digest,
      "the refusal names neither the candidate nor the snapshot"
    )

    pass(
      "why: a planned time names its candidate, model plan and context, and one used step per snapshot input; the outsider learns nothing"
    )
  end

  # Demo step 5: a value a provider wrote names the outbound call that returned it. The
  # coordinator asks for a credential's activation, a committee member approves it, the
  # governed act calls the registry (the demo's in-process fake) and records its reference with
  # the call's own id; the explanation of the reference names that call and the write.
  defp why_names_the_outbound_call!(people, tenant, admin) do
    clinic = Credentialing.DemoData.populate(tenant)
    credential = Enum.find(clinic.credentials, &(&1.number == "DEMO-PT-0001"))
    activate = "AshEnterprise.Credentialing.Credential.activate_credential"
    as_person = fn user -> [actor: person(user, tenant), tenant: tenant] end
    oban = [actor: SystemActor.oban(), tenant: tenant]

    expect!(
      is_nil(credential.registry_reference) and is_nil(credential.registry_call_id),
      "the credential starts with no registry reference and no call",
      nil,
      {credential.registry_reference, credential.registry_call_id}
    )

    row =
      Execution.invoke!(
        activate,
        %{"id" => credential.id},
        %{key: "planning-demo:activate:#{credential.id}"},
        as_person.(clinic.coordinator)
      )

    expect!(
      row.status == :awaiting_approval,
      "the request waits for a second person",
      :awaiting_approval,
      row.status
    )

    task =
      HumanTask
      |> Ash.Query.filter(subject_id == ^row.id and node_id == ^Approval.key())
      |> Ash.read_one!(authorize?: false, tenant: tenant)

    HumanTask
    |> Ash.ActionInput.for_action(
      :approve,
      %{record_id: task.id},
      as_person.(hd(clinic.committee))
    )
    |> Ash.run_action!()

    Execution.apply_invocation_decision!(row, oban)
    settled = await_invocation!(row.id, oban)

    expect!(
      settled.status == :succeeded,
      "the governed activation ran and succeeded",
      :succeeded,
      settled.status
    )

    activated = Ash.get!(Credential, credential.id, authorize?: false, tenant: tenant)

    expect!(
      is_binary(activated.registry_reference) and is_binary(activated.registry_call_id),
      "the credential records the registry's reference and the call's own id",
      :both,
      {activated.registry_reference, activated.registry_call_id}
    )

    address = "#{Provenance.base()}/credential/#{credential.id}#registry_reference"

    {:ok, %{explanation: explanation}} =
      Provenance.explain(address, actor: person(clinic.coordinator, tenant), tenant: tenant)

    [call | _] = explanation.steps

    expect!(
      call.relation == :was_generated_by and
        call.activity == "operation_call:" <> activated.registry_call_id,
      "the first step is the outbound call, by its own id",
      "operation_call:" <> activated.registry_call_id,
      call.activity
    )

    expect!(
      call.summary =~ "credential_registry activate call",
      "it names the provider and the operation",
      "credential_registry activate call",
      call.summary
    )

    # The coordinator may not read the audit log: the call is named, the event is not.
    refute!(
      Enum.any?(explanation.steps, &audit_step?/1),
      "a reader without the audit grant is not shown the audit event"
    )

    # A person who may read it is also shown the write that recorded the reference.
    {:ok, %{explanation: audited}} =
      Provenance.explain(address, actor: person(admin, tenant), tenant: tenant)

    expect!(
      Enum.any?(audited.steps, &audit_step?/1),
      "the write that recorded it follows, as an audit event",
      :an_audit_step,
      Enum.map(audited.steps, & &1.activity)
    )

    expect!(
      hd(audited.steps).execution_context == :live,
      "the call names the execution context the write was stamped with",
      :live,
      hd(audited.steps).execution_context
    )

    expect!(
      is_nil(call.execution_context),
      "a reader who cannot read the audit event is not told a context: not recorded, never live",
      nil,
      call.execution_context
    )

    expect!(
      hd(audited.steps).activity == call.activity,
      "the audited answer names the same call",
      call.activity,
      hd(audited.steps).activity
    )

    shown = inspect(explanation) <> inspect(audited)

    refute!(
      shown =~ credential.number,
      "the answer carries not the licence number the registry was sent"
    )

    outsider =
      Provenance.explain("#{Provenance.base()}/credential/#{credential.id}#registry_reference",
        actor: people.outsider,
        tenant: tenant
      )

    refute!(
      inspect(outsider) =~ activated.registry_call_id,
      "a person with no credential grant learns nothing of the call"
    )

    pass(
      "why: a registry reference names the outbound call that returned it, and the write that recorded it; the outsider learns nothing"
    )
  end

  # Waits for the execution job (this VM's queue, or the instance's) to settle the row.
  defp await_invocation!(id, opts) do
    _ = Oban.drain_queue(queue: :execution)

    Enum.reduce_while(1..60, nil, fn _, _ ->
      row = Execution.get_invocation!(id, opts)

      if row.status in [:ready, :running, :executing] do
        Process.sleep(500)
        {:cont, row}
      else
        {:halt, row}
      end
    end)
  end

  defp audit_step?(step),
    do: is_binary(step.activity) and String.starts_with?(step.activity, "audit_event:")

  defp person(user, tenant), do: ActorContext.attach(user, ActorContext.build(user, tenant: tenant))

  # --- plumbing ------------------------------------------------------------------------------

  defp candidate!(person, tenant, id),
    do: Planning.get_planning_candidate!(id, actor: person, tenant: tenant, load: @preview)

  defp preview(candidate), do: Map.take(candidate, @preview)

  defp scheduled(person, tenant),
    do:
      Task
      |> Ash.Query.filter(not is_nil(scheduled_start_at))
      |> Ash.count!(actor: person, tenant: tenant)

  defp explain(actor, tenant, id, field),
    do:
      Provenance.explain("#{Provenance.base()}/task/#{id}##{field}", actor: actor, tenant: tenant)

  defp table_counts(tenant) do
    for resource <- [
          Planning.ModelVersion,
          Planning.Binding,
          Planning.Run,
          Planning.Candidate,
          Planning.CheckResult,
          Task
        ] do
      {resource, Ash.count!(resource, authorize?: false, tenant: tenant)}
    end
  end

  defp event_count(tenant), do: Ash.count!(EventLog, authorize?: false, tenant: tenant)

  defp expect!(true, _what, _expected, _got), do: :ok

  defp expect!(false, what, expected, got),
    do: raise("#{what}: expected #{inspect(expected)}, got #{inspect(got)}")

  defp refute!(false, _message), do: :ok
  defp refute!(true, message), do: raise(message)

  defp pass(message), do: IO.puts("PASS  #{message}")
end

PlanningDemo.run()
