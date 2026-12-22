defmodule AshEnterprise.Execution.DelegationTest do
  @moduledoc """
  An agent run that gives part of its work to another agent (`AshAgent.Delegation`, ADR
  0056), through this application's own policies, start grants, approvals, tenancy,
  sealing, audit and sweeps. A child never has more than its parent, and one that did not
  succeed never reads as if it had.

  The arithmetic and the races of the package are tested in the package.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.Execution.Delegating
  import AshEnterprise.Test.Execution.Runs

  require Ash.Query

  alias AshAcceptance.AgentRun.Criterion
  alias AshAgent.Invocation.Executor
  alias AshEnterprise.Bpmn.{Definition, Instance}
  alias AshEnterprise.Erasure
  alias AshEnterprise.Erasure.Shredded
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Explorer, Invocation, ReviewPacket, Run}
  alias AshEnterprise.Execution.Missions.AgentRuns
  alias AshEnterprise.ExecutionSources
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security
  alias AshEnterprise.Test.Execution, as: Clinic
  alias AshEnterprise.Test.Execution.{Authority, ClinicianFile, ClinicNote}
  alias AshEnterprise.Test.Execution.Delegating.Addressee

  setup do
    in_zone!()
    clinic = clinic!()
    {_lead, helper} = agents!(clinic)
    %{clinic: clinic, nurse: clinic.nurse, helper: helper}
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]

  defp of(%{id: id}), do: [query: [filter: [run_id: id]]]

  defp notes(tenant, title),
    do: Clinic.list_notes!(query: [filter: [title: title]], tenant: tenant, authorize?: false)

  defp finished(run) do
    id = run.id

    Execution.list_run_finished!(
      query: [filter: [subject: id]],
      authorize?: false,
      tenant: run.organization_id
    )
  end

  @delegate "AshEnterprise.Execution.Run.delegate"

  # Why a refused call was refused, in words: content, sealed with the call's arguments.
  defp why(call) do
    %{rejection_details: %{"errors" => errors}} =
      Ash.load!(call(call), [:rejection_details], oban(call.organization_id))

    Enum.map_join(errors, "; ", & &1["message"])
  end

  # A clinic whose two agents run as the automation principal `name`.
  defp automated_clinic!(name) do
    clinic = clinic!()
    agents!(clinic, %{authority: %{"type" => "automation", "name" => name}})
    clinic
  end

  describe "a delegation from start to end" do
    test "a child does its part under its parent, and the parent reads its report",
         %{nurse: nurse, clinic: clinic, helper: helper} do
      title = "SYNTHETIC: allergic to penicillin #{System.unique_integer([:positive])}"
      run = lead!(nurse)
      {waiting, child} = delegated!(run)

      # One child for one call, which waits for it.
      assert {waiting.status, waiting.effect_ref} == {:dispatched, child.id}
      assert {child.parent_run_id, child.root_run_id} == {run.id, run.id}
      assert child.delegated_by_id == waiting.id
      assert child.agent_version_id == helper.id

      # It is the same person's, in the same clinic, under the same request and scope.
      assert child.owner_id == nurse.user.id
      assert child.organization_id == clinic.tenant
      assert child.executing_principal == run(run).executing_principal
      assert child.correlation_id == run.correlation_id
      assert child.erasure_scope_id == run.erasure_scope_id
      assert_enqueued(worker: Run.StepWorker, args: %{"primary_key" => %{"id" => child.id}})

      # It is offered what it was given, and what it does is a governed call of its own.
      script!([{:tools, [record_call("n1", title)]}])
      flush_requests()
      assert :waiting = step!(child)
      assert_received {:model_request, _messages, ["clinic_note_record"], _opts}
      assert [%{status: :ready} = note] = invocations(child)
      assert {:ok, :succeeded} = execute(note)
      assert [%{owner_id: owner}] = notes(clinic.tenant, title)
      assert owner == nurse.user.id
      assert :completed = reported!(child)

      # Its report is the call's result.
      told = call(waiting) |> Ash.load!([:result], oban(clinic.tenant))
      assert told.status == :succeeded

      assert %{"status" => "succeeded", "report" => %{"summary" => "SYNTHETIC: noted"}} =
               told.result

      script!([{:text, "SYNTHETIC: done"}])
      assert :completed = step!(run)

      # Each is announced once, under its own id.
      assert [%{data: %{"status" => "completed"}}] = finished(child)
      assert [%{data: %{"status" => "completed"}}] = finished(run)
    end

    test "the parent's budget counts its child once, and each model call is its own run's",
         %{nurse: nurse} do
      run = lead!(nurse)
      {_call, child} = delegated!(run)
      before = run(run)
      assert %{"held" => held} = before.delegated
      assert Map.keys(held) == [child.id]

      assert :completed = reported!(child)
      child = run(child)
      parent = run(run)

      assert child.budget_spent > 0
      assert parent.budget_spent == before.budget_spent + child.budget_spent
      assert parent.delegated["held"] == %{}
      assert parent.budget_reserved == 0

      assert [{first, :ok}, {_second, :ok}] = model_calls(child)
      assert first =~ "run:#{child.id}:"
      assert [{"run:" <> _, :ok}] = model_calls(run)

      # A reader of both is told that the parent's figure holds the child's.
      {entries, _reports} =
        ExecutionSources.collect(
          [{:run, ExecutionSources.Run, limit: 20}],
          %{correlation_id: nil, refs: MapSet.new(["run:#{run.id}"])},
          actor: nurse.actor,
          tenant: nurse.tenant
        )

      assert %{cost: %{tokens: spent, children: true}} =
               Enum.find(entries, &(&1.source_ref == "run:#{run.id}"))

      assert spent == parent.budget_spent
      entry = Enum.find(entries, &(&1.source_ref == "run:#{child.id}"))
      assert entry.parent_ref == "run:#{run.id}"
      assert entry.cost == %{tokens: child.budget_spent}

      # A trace that starts at the child holds its parent too, whose steps it reads.
      {entries, _reports} =
        ExecutionSources.collect(
          [{:run, ExecutionSources.Run, limit: 20}],
          %{correlation_id: nil, refs: MapSet.new(["run:#{child.id}"])},
          as(nurse)
        )

      assert Enum.sort(Enum.map(entries, & &1.source_ref)) ==
               Enum.sort(["run:#{run.id}", "run:#{child.id}"])
    end

    test "a child is sealed with its parent's subject, and erased with it", %{nurse: nurse} do
      scope =
        Erasure.ensure_scope!(
          :data_subject,
          "clinician:#{Ash.UUID.generate()}",
          %{label: "Clinician"},
          actor: SystemActor.system()
        )

      file = Clinic.open_clinician_file!("SYNTHETIC: Dana Reyes", scope.id, as(nurse))

      {:ok, run} =
        Execution.start_agent_run(
          lead(),
          "SYNTHETIC: write up Dana Reyes",
          %{subject_type: inspect(ClinicianFile), subject_id: file.id},
          as(nurse)
        )

      # The file was put under another scope since: its parent's is still the child's.
      other =
        Erasure.ensure_scope!(
          :data_subject,
          "clinician:#{Ash.UUID.generate()}",
          %{label: "Clinician"},
          actor: SystemActor.system()
        )

      Ash.Seed.update!(file, %{erasure_scope_id: other.id}, tenant: nurse.tenant)

      {_call, child} = delegated!(run)
      assert child.erasure_scope_id == scope.id
      assert {child.subject_type, child.subject_id} == {run.subject_type, run.subject_id}

      script!([{:tools, [record_call("n1", "SYNTHETIC: Dana Reyes")]}])
      :waiting = step!(child)
      [note] = invocations(child)
      {:ok, :succeeded} = execute(note)
      assert :completed = reported!(child)

      Erasure.shred_scope!(scope, scope.ref, "the clinician asked", authorize?: false)
      read = Execution.get_agent_run!(child.id, [load: [:input, :output]] ++ as(nurse))
      assert %Shredded{} = read.input
      assert %Shredded{} = read.output

      steps = Execution.list_agent_steps!([load: [:parts]] ++ of(child) ++ as(nurse))
      assert steps != []
      assert Enum.all?(steps, &match?(%Shredded{}, &1.parts))
      assert %{args: %Shredded{}} = Ash.load!(call(note), [:args], oban(nurse.tenant))
    end

    test "a child is given no variables, which are stored outside its seal",
         %{nurse: nurse, clinic: clinic} do
      %{key: addressee} = published!(clinic, %{}, Addressee)
      run = lead!(nurse)
      about = %{"agent" => addressee, "variables" => %{"who" => "SYNTHETIC: Dana Reyes"}}

      {call, child} = delegated!(run, about)

      assert child == nil
      assert children(run) == []
      assert call.status == :failed
      assert why(call) =~ "no variables"
      refute why(call) =~ "Dana"

      # A person who starts the same agent gives them as before.
      assert {:ok, %{variables: %{"who" => "SYNTHETIC"}}} =
               Execution.start_agent_run(
                 addressee,
                 "SYNTHETIC: a note",
                 %{variables: %{"who" => "SYNTHETIC"}},
                 as(nurse)
               )
    end

    test "what a child did counts in what its parent's run is judged on", %{nurse: nurse} do
      run = lead!(nurse)
      {_call, child} = delegated!(run)
      title = "SYNTHETIC: judged #{System.unique_integer([:positive])}"
      script!([{:tools, [record_call("d1", title)]}])
      :waiting = step!(child)
      [note] = invocations(child)
      {:ok, :succeeded} = execute(note)
      assert :completed = reported!(child)

      {:ok, evidence} = AgentRuns.evidence(run(run), tenant: run.organization_id)
      target = "AshEnterprise.Test.Execution.ClinicNote.record"

      # The child's call has the id the parent's has ("d1"), and is told apart from it.
      assert ["run_delegate", "clinic_note_record"] = Enum.map(evidence.tool_calls, & &1["name"])
      assert [@delegate, ^target] = Enum.map(evidence.tool_calls, & &1["target"])
      assert Enum.sort(Enum.map(evidence.invocations, & &1["target"])) == [@delegate, target]
      assert evidence.step_count == run(run).step_count + run(child).step_count
      assert Enum.any?(evidence.records, &(&1["action"] == "record"))

      for type <- ["tool_not_called", "prohibited_effect"] do
        criterion = %{
          "id" => "c",
          "version" => 1,
          "wording" => "No note is recorded.",
          "observe" => [%{"type" => type, "target" => target}]
        }

        assert Criterion.verdict(criterion, [evidence])["verdict"] == "not_met"
      end
    end

    test "a child names the process its parent does, whose cancellation finds both",
         %{nurse: nurse, clinic: clinic} do
      instance = instance!(clinic.tenant)
      run = nurse |> lead!() |> set!(process_instance_id: Ecto.UUID.dump!(instance.id))
      {_call, child} = delegated!(run)
      assert child.process_instance_id == instance.id

      %{where: where} = AshOban.Info.oban_trigger(Run, :cancel_with_instance)

      swept = fn ->
        Run
        |> Ash.Query.do_filter(where)
        |> Ash.read!(oban(clinic.tenant))
        |> MapSet.new(& &1.id)
      end

      assert swept.() == MapSet.new()

      AshEnterprise.Repo.query!("UPDATE bpmn_instances SET status = 'cancelled' WHERE id = $1", [
        Ecto.UUID.dump!(instance.id)
      ])

      assert swept.() == MapSet.new([run.id, child.id])
    end

    # A process instance as the engine leaves one that waits.
    defp instance!(tenant) do
      opts = [actor: SystemActor.process(), tenant: tenant]

      definition =
        Definition.create!(
          %{
            key: "synthetic.delegating",
            name: "SYNTHETIC",
            xml: """
            <?xml version="1.0" encoding="UTF-8"?>
            <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL">
              <bpmn2:process id="P" isExecutable="true">
                <bpmn2:startEvent id="S"><bpmn2:outgoing>F</bpmn2:outgoing></bpmn2:startEvent>
                <bpmn2:endEvent id="E"><bpmn2:incoming>F</bpmn2:incoming></bpmn2:endEvent>
                <bpmn2:sequenceFlow id="F" sourceRef="S" targetRef="E"/>
              </bpmn2:process>
            </bpmn2:definitions>
            """
          },
          opts
        )

      Ash.Seed.seed!(
        Instance,
        %{
          definition_id: definition.id,
          definition_version: definition.version,
          status: :running,
          subject_type: "AshEnterprise.Accounts.Organization",
          subject_id: tenant,
          organization_id: tenant
        },
        tenant: tenant
      )
    end
  end

  describe "a child that did not succeed" do
    # The child has used what it was granted, as its next claim finds it.
    defp exhausted!(child), do: set!(child, budget_spent: child.budget_limit)

    defp outcome(run), do: Explorer.outcome(run(run))

    test "that used up its budget ends as exhausted, cannot be extended, and its parent may start another",
         %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      {call, child} = delegated!(run)
      exhausted!(child)

      assert step!(child) == :failed
      assert %{status: :failed, failure_class: :budget} = run(child)
      assert outcome(child) == :exhausted

      # The parent is told, and not that it worked.
      told = call(call)
      assert told.status == :failed
      assert told.error_code =~ "child_exhausted"
      assert [%{data: %{"status" => "failed", "failure_class" => "budget"}}] = finished(child)

      assert {:error, _refused} =
               Execution.extend_agent_run_budget(run(child), 1_000, as(clinic.admin))

      assert run(child).status == :failed

      # It has budget left, and starts another, which succeeds.
      assert run(run).status == :waiting
      {again, second} = delegated!(run, %{}, "d2")
      assert again.status == :dispatched
      assert second.id != child.id
      assert :completed = reported!(second)
      assert outcome(second) == :succeeded
      assert call(again).status == :succeeded
    end

    test "a child still at work is not extended either", %{nurse: nurse, clinic: clinic} do
      {_call, child} = nurse |> lead!() |> delegated!()
      before = run(child)

      assert {:error, _refused} =
               Execution.extend_agent_run_budget(before, 1_000, as(clinic.admin))

      assert run(child).budget_limit == before.budget_limit
    end

    test "a run that is no child still waits on its budget, until someone extends it",
         %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      exhausted!(run)
      step!(run)
      assert %{status: :waiting, blocked_on: :budget} = run(run)
      assert outcome(run) == :waiting

      {:ok, extended} = Execution.extend_agent_run_budget(run(run), 5_000, as(clinic.admin))
      assert extended.status == :queued
    end

    test "that ran out of time ends as exhausted", %{nurse: nurse} do
      {call, child} = nurse |> lead!() |> delegated!()
      set!(child, deadline_at: DateTime.add(DateTime.utc_now(), -60, :second))
      assert step!(child) == :failed
      assert outcome(child) == :exhausted
      assert call(call).error_code =~ "child_exhausted"
    end

    test "whose answer does not read as a report is unreadable", %{nurse: nurse} do
      {call, child} = nurse |> lead!() |> delegated!()
      script!(List.duplicate({:text, "SYNTHETIC: all good, everything worked"}, 4))

      outcome =
        Enum.reduce_while(1..4, nil, fn _try, _last ->
          case step!(child) do
            :queued -> {:cont, :queued}
            ended -> {:halt, ended}
          end
        end)

      assert outcome == :failed
      assert outcome(child) == :unreadable
      assert %{status: :failed, error_code: "child_unreadable" <> _} = call(call)
    end

    test "that was cancelled is cancelled", %{nurse: nurse, clinic: clinic} do
      {call, child} = nurse |> lead!() |> delegated!()
      {:ok, _} = Execution.request_agent_run_cancel(run(child), as(clinic.admin))
      assert outcome(child) == :cancelled
      assert %{status: :failed, error_code: "child_cancelled" <> _} = call(call)
      assert run(child).delegation["used"]
    end
  end

  describe "who may" do
    test "nobody starts a child by calling the action, an administrator included",
         %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      {_id, _name, %{"input" => input}} = delegate("d1")

      for member <- [nurse, clinic.admin] do
        assert {:error, _refused} =
                 Run
                 |> Ash.ActionInput.for_action(:delegate, input, as(member))
                 |> Ash.run_action()
      end

      assert children(run) == []
    end

    test "a request a person makes in their run's name starts nothing", %{nurse: nurse} do
      run = lead!(nurse)
      # The run asked for one child, and waits for it: the state a call of its own would find.
      {call, child} = delegated!(run)
      {_id, _name, %{"input" => input}} = delegate("d1")

      for parent <- [
            %{},
            %{run_id: run.id},
            %{run_id: run.id, tool_call_id: "d2", step_seq: call.step_seq}
          ] do
        assert {:ok, row} =
                 Execution.request_invocation(
                   %{
                     target: @delegate,
                     args: input,
                     parent: parent,
                     invocation_key: "made-up-#{System.unique_integer([:positive])}"
                   },
                   as(nurse)
                 )

        assert row.run_id == parent[:run_id]
        execute(row)
        assert %{status: :failed, error_code: "delegation_refused"} = call(row)
        said = if(parent == %{}, do: "only an agent run", else: "did not make this call")
        assert why(row) =~ said
      end

      assert Enum.map(children(run), & &1.id) == [child.id]
    end

    test "only the package holds or settles a grant", %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      {_call, child} = delegated!(run)
      before = run(run)
      meters = Map.new(~w(prompt_tokens output_tokens tool_calls seconds tokens), &{&1, 1})
      held = %{child_id: Ash.UUID.generate(), grant: meters}
      used = %{child_id: child.id, used: meters}

      for member <- [nurse, clinic.admin],
          {action, input} <- [hold_grant: held, settle_grant: used] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 before |> Ash.Changeset.for_update(action, input, as(member)) |> Ash.update()
      end

      assert run(run).delegated == before.delegated
    end

    test "a person without the other agent's start grant cannot have their agent start it",
         %{nurse: nurse, clinic: clinic} do
      revoke_start!(clinic, helper())
      run = lead!(nurse)
      {call, child} = delegated!(run)
      assert child == nil
      assert {call.status, call.failure_class} == {:failed, :denied}
      assert children(run) == []
      assert run(run).delegated == %{}
    end

    test "a start grant taken away stops the child at its next step, not its parent",
         %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      {call, child} = delegated!(run)
      revoke_start!(clinic, helper())
      flush_requests()

      assert step!(child) == :failed
      assert %{failure_class: :denied, error_code: "no_authority: no_start_grant"} = run(child)
      refute_received {:model_request, _, _, _}
      assert call(call).status == :failed

      script!([{:text, "SYNTHETIC: I do it myself"}])
      assert step!(run) == :completed
    end

    test "an agent that runs as a principal may delegate, and its child is that principal" do
      clinic = automated_clinic!("evidence_admitter")
      run = lead!(clinic.nurse)
      assert %{type: :automation, id: "evidence_admitter"} = run.executing_principal

      {call, child} = delegated!(run)
      assert call.status == :dispatched
      assert %{type: :automation, id: "evidence_admitter"} = child.executing_principal
      assert child.executing_principal.on_behalf_of == clinic.nurse.user.id
      assert child.owner_id == clinic.nurse.user.id
    end

    test "that grant path admits no other action, no system actor and no other tenant" do
      alias AshEnterprise.Security.Checks.AgentDelegation

      clinic = automated_clinic!("evidence_admitter")
      run = lead!(clinic.nurse)
      {:ok, agent} = AshEnterprise.Execution.Identity.actor_for(run)
      other = clinic!().tenant

      asks = fn actor, action, tenant ->
        AgentDelegation.filter(
          actor,
          %{action: Ash.Resource.Info.action(Run, action), subject: %{tenant: tenant}},
          []
        )
      end

      assert asks.(agent, :delegate, clinic.tenant)
      refute asks.(agent, :delegate, other)
      refute asks.(agent, :delegate, nil)
      refute asks.(clinic.nurse.actor, :delegate, clinic.tenant)
      refute asks.(SystemActor.oban(), :delegate, clinic.tenant)

      context = Security.ActorContext.for_actor(agent)
      system = Security.ActorContext.attach(agent, %{context | system?: true})
      refute asks.(system, :delegate, clinic.tenant)

      for action <- [:start, :read, :request_cancel, :extend, :hold_grant, :settle_grant],
          do: refute(asks.(agent, action, clinic.tenant))
    end

    defp revoke_start!(clinic, key) do
      for %{agent_key: ^key} = grant <- Security.AgentStartGrant.read!(as(clinic.admin)),
          do: Security.AgentStartGrant.destroy!(grant, as(clinic.admin))
    end
  end

  describe "never more than its parent" do
    test "a tool the parent does not have is refused, though the other agent has it",
         %{nurse: nurse} do
      run = lead!(nurse)
      {call, nil} = delegated!(run, %{"tools" => ["clinic_note_record_screened"]})
      assert why(call) =~ "is not one of your tools"
      assert children(run) == []
    end

    test "why it was refused is sealed with the call, and its code says only that it was",
         %{nurse: nurse} do
      run = lead!(nurse)
      # A model can write anything where a tool's name goes.
      name = "synthetic_dana_reyes_#{System.unique_integer([:positive])}"
      {call, nil} = delegated!(run, %{"tools" => [name]})

      assert {call.status, call.error_code} == {:failed, "delegation_refused"}

      # Its requester and its model read it; the row and its audit events do not show it.
      assert why(call) =~ name
      script!([{:text, "SYNTHETIC: done"}])
      flush_requests()
      :completed = step!(run)
      assert_received {:model_request, messages, _tools, _opts}
      %{content: parts} = Enum.find(messages, &(&1.role == :tool))
      assert Enum.map_join(parts, & &1.text) =~ name

      for {table, key} <- [{"exec_invocations", "id"}, {"audit_events", "record_id"}] do
        %{rows: rows} =
          AshEnterprise.Repo.query!(
            "SELECT to_jsonb(t)::text FROM #{table} t WHERE t.#{key}::text = $1",
            [call.id]
          )

        assert rows != []
        for [row] <- rows, do: refute(row =~ name)
      end
    end

    test "a child cannot delegate further unless its agent only coordinates", %{nurse: nurse} do
      run = lead!(nurse)
      {call, nil} = delegated!(run, %{"tools" => ["clinic_note_record", "run_delegate"]})
      assert call.status == :failed
      assert children(run) == []
    end

    test "it reaches only the records its person does, as their grants are now",
         %{clinic: clinic} do
      keeper = Authority.note_keeper!(clinic.admin, :basic)
      for key <- [lead(), helper()], do: Authority.start_grant!(clinic.admin, keeper, key)
      mine = Authority.note!(keeper, "SYNTHETIC: mine")
      theirs = Authority.note!(clinic.nurse, "SYNTHETIC: theirs")

      retitle = fn id, note ->
        {id, "clinic_note_retitle",
         %{"input" => %{"title" => "SYNTHETIC: retitled"}, "id" => note.id}}
      end

      {_call, child} = keeper |> lead!() |> delegated!(%{"tools" => ["clinic_note_retitle"]})
      script!([{:tools, [retitle.("r1", mine), retitle.("r2", theirs)]}])
      step!(child)
      for row <- invocations(child), row.status == :ready, do: execute(row)
      assert Authority.title(clinic.tenant, mine.id) == "SYNTHETIC: retitled"
      assert Authority.title(clinic.tenant, theirs.id) == "SYNTHETIC: theirs"

      # A role taken away between a child's request and its run.
      other = Authority.note!(keeper, "SYNTHETIC: another")
      {_call, child} = keeper |> lead!() |> delegated!(%{"tools" => ["clinic_note_retitle"]})
      script!([{:tools, [retitle.("r3", other)]}])
      step!(child)
      [row] = invocations(child)
      Authority.revoke_roles!(keeper)
      execute(row)
      assert %{status: :failed, failure_class: :denied} = call(row)
      assert Authority.title(clinic.tenant, other.id) == "SYNTHETIC: another"
    end

    test "its calls ask for their own approval, which starting it did not give",
         %{nurse: nurse, clinic: clinic} do
      title = "SYNTHETIC: start the protocol #{System.unique_integer([:positive])}"
      run = lead!(nurse)
      {call, child} = delegated!(run, %{"tools" => ["clinic_note_record_approved"]})
      assert call.status == :dispatched

      script!([
        {:tools, [{"a1", "clinic_note_record_approved", %{"input" => %{"title" => title}}}]}
      ])

      step!(child)
      [asked] = invocations(child)
      assert asked.status == :awaiting_approval
      assert notes(clinic.tenant, title) == []
      task = Ash.load!(asked, :approval_task, authorize?: false).approval_task

      # Not its own requester's to give.
      assert {:error, _refused} =
               AshEnterprise.Bpmn.HumanTask
               |> Ash.ActionInput.for_action(:approve, %{record_id: task.id}, as(nurse))
               |> Ash.run_action()

      assert call(asked).status == :awaiting_approval
      assert run(child).status == :waiting
      assert run(run).status == :waiting
    end

    test "nobody in another clinic reads or stops it, or is told it exists", %{nurse: nurse} do
      {_call, child} = nurse |> lead!() |> delegated!()
      other = clinic!()

      assert {:error, error} = Execution.get_agent_run(child.id, as(other.admin))
      assert Exception.message(error) =~ "not found"
      assert Explorer.detail("run:#{child.id}", as(other.admin)) == :unreadable

      assert {:error, _refused} =
               Execution.request_agent_run_cancel(run(child), as(other.admin))

      assert run(child).status == :queued
    end

    test "a run that is not live starts no child: its call is answered from its fixtures",
         %{clinic: clinic} do
      for key <- [lead(), helper()], do: Authority.start_grant!(clinic.admin, clinic.admin, key)

      for mode <- [:eval, :shadow] do
        {:ok, run} =
          Execution.start_agent_run(
            lead(),
            "SYNTHETIC: rehearse",
            %{mode: mode, fixtures: %{@delegate => %{"status" => "SYNTHETIC"}}},
            as(clinic.admin)
          )

        assert run.mode == mode
        {call, child} = delegated!(run)
        assert child == nil
        assert call.mode == mode
        assert {call.status, call.simulated} == {:succeeded, true}
        assert Ash.load!(call, [:result], as(clinic.admin)).result == %{"status" => "SYNTHETIC"}
        assert children(run) == []
      end
    end

    test "nothing started in a scenario is an agent run, so none delegates out of one",
         %{nurse: nurse, clinic: clinic} do
      assert {:error, error} =
               Execution.start_agent_run(
                 lead(),
                 "SYNTHETIC: in a plan",
                 [context: %{shared: %{world: {:plan, "SYNTHETIC"}}}] ++ as(nurse)
               )

      assert Exception.message(error) =~ "not part of the scenario"
      assert Execution.list_agent_runs!(authorize?: false, tenant: clinic.tenant) == []

      # Nor does a live run's call, carried out in one, start a child in either world.
      run = lead!(nurse)
      script!([{:tools, [delegate("d1")]}])
      :waiting = step!(run)
      in_plan = [context: %{shared: %{world: {:plan, "SYNTHETIC"}}}]
      Executor.execute(Invocation, call(run, "d1").id, in_plan ++ oban(clinic.tenant))
      assert children(run) == []
    end
  end

  describe "holding, stopping and recovering" do
    defp needs_step?(run),
      do: Ash.load!(run(run), :needs_step, oban(run.organization_id)).needs_step

    test "a paused run holds its child, and resuming lets it go on",
         %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      {_call, child} = delegated!(run)
      assert needs_step?(child)

      {:ok, _paused} = Execution.pause_agent_run(run.id, as(clinic.admin))
      refute needs_step?(child)
      flush_requests()
      step!(child)
      refute_received {:model_request, _, _, _}
      assert run(child).status == :queued
      assert run(child).paused_at == nil

      {:ok, _resumed} = Execution.resume_agent_run(run.id, as(clinic.admin))
      assert needs_step?(child)
      assert :completed = reported!(child)
    end

    test "cancelling a run cancels its child and what that waits for, and announces both",
         %{nurse: nurse, clinic: clinic} do
      run = lead!(nurse)
      {call, child} = delegated!(run, %{"tools" => ["clinic_note_record_approved"]})

      script!([
        {:tools, [{"a1", "clinic_note_record_approved", %{"input" => %{"title" => "SYNTHETIC"}}}]}
      ])

      step!(child)
      [asked] = invocations(child)
      {:ok, cancelled} = Execution.request_agent_run_cancel(run(run), as(clinic.admin))

      assert cancelled.status == :cancelled
      assert run(child).status == :cancelled
      assert call(asked).status == :cancelled
      assert call(call).status in [:cancelled, :failed]
      assert run(run).delegated["held"] == %{}

      for stopped <- [run, child],
          do: assert([%{data: %{"status" => "cancelled"}}] = finished(stopped))
    end

    test "a child whose worker died is found by the same sweep and goes on on its grant",
         %{nurse: nurse} do
      {_call, child} = nurse |> lead!() |> delegated!()
      script!([{:exit, :killed}])
      catch_exit(step!(child))
      assert run(child).status == :running
      elapse_lease!(child)

      %{where: where} = AshOban.Info.oban_trigger(Run, :recover)

      found = Run |> Ash.Query.do_filter(where) |> Ash.read!(oban(child.organization_id))

      assert Enum.map(found, & &1.id) == [child.id]
      Execution.recover_agent_run!(run(child), oban(child.organization_id))
      recovered = run(child)
      assert recovered.status == :queued
      assert recovered.budget_limit == child.budget_limit

      assert :completed = reported!(child)
    end

    test "a person who leaves takes the whole tree out of work", %{nurse: nurse} do
      run = lead!(nurse)
      {call, child} = delegated!(run)

      nurse.user
      |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false)
      |> Ash.update!()

      flush_requests()
      assert step!(child) == :failed
      assert %{failure_class: :denied, error_code: "no_authority: inactive"} = run(child)
      assert call(call).status == :failed
      assert step!(run) == :failed
      assert run(run).failure_class == :denied
      refute_received {:model_request, _, _, _}

      # Both are the leaver's, and counted once each.
      held = AshEnterprise.Accounts.Offboarding.Holdings.of(nurse.user.id, nurse.tenant)
      assert held["owned_records"][inspect(Run)] == 2
    end
  end

  describe "what a reader is told" do
    test "a child names its parent, and a parent its children with how each stands",
         %{nurse: nurse} do
      run = lead!(nurse)
      {_call, child} = delegated!(run)
      exhausted!(child)
      step!(child)

      assert {:ok, %{parent: nil, children: [listed]}} =
               Explorer.detail("run:#{run.id}", as(nurse))

      assert listed == %{id: child.id, agent_key: helper(), outcome: :exhausted}

      assert {:ok, %{parent: parent, children: []}} =
               Explorer.detail("run:#{child.id}", as(nurse))

      assert %{agent_key: "clinic.referral_lead", outcome: :waiting} = parent
    end

    test "a child that finished after its call had ended is no success: nobody read its report",
         %{nurse: nurse} do
      run = lead!(nurse)
      {call, child} = delegated!(run)
      :completed = reported!(child)
      timed_out!(call)

      assert {:ok, %{children: [%{outcome: :unreadable}]}} =
               Explorer.detail("run:#{run.id}", as(nurse))
    end

    test "every way a run stands has a word, and only one is a success" do
      outcome = &Explorer.outcome(struct(Run, &1))

      assert outcome.(status: :completed) == :succeeded

      for {run, expected} <- [
            {[status: :failed, failure_class: :budget], :exhausted},
            {[status: :failed, failure_class: :timeout], :exhausted},
            {[status: :failed, failure_class: :rejected, error_code: "empty_turn"], :unreadable},
            {[status: :failed, failure_class: :denied], :failed},
            {[status: :failed], :failed},
            {[status: :cancelled], :cancelled},
            {[status: :queued], :waiting},
            {[status: :waiting, blocked_on: :tools], :waiting},
            {[status: :running], :running},
            {[status: :something_new], :uncertain},
            {[status: nil], :uncertain}
          ],
          do: assert(outcome.(run) == expected)
    end

    test "an approver is shown which version of the other agent a call starts",
         %{nurse: nurse, helper: helper} do
      {call, _child} = nurse |> lead!() |> delegated!()

      assert [%{"agent" => agent, "version" => version, "id" => id}] = call.preconditions
      assert {agent, version, id} == {helper(), helper.version, helper.id}

      # No execution source was read here, so the evidence is incomplete, and says so.
      assert {:incomplete, [shown], _why} = ReviewPacket.evidence(call, {:ok, [], []})
      assert shown == "agent:clinic.referral_helper@#{helper.version}"
    end
  end

  # The call as it stands when its deadline passed during its child's last step.
  defp timed_out!(call) do
    import Ecto.Query, only: [from: 2]

    {1, _} =
      AshEnterprise.Repo.update_all(
        from(i in "exec_invocations", where: i.id == type(^call.id, Ecto.UUID)),
        set: [status: "failed", failure_class: "timeout"]
      )
  end

  defp flush_requests do
    receive do
      {:model_request, _, _, _} -> flush_requests()
    after
      0 -> :ok
    end
  end

  # The note resource is named so its tools' names above are the ones it has.
  test "the tools these tests name exist" do
    assert Enum.all?(
             [:record, :record_approved, :retitle, :record_screened],
             &Ash.Resource.Info.action(ClinicNote, &1)
           )
  end
end
