defmodule AshEnterprise.Provenance.DelegatedTest do
  @moduledoc """
  Delegated writes in the audit explainer (ADR 0078, section 2, agents mapped
  once): an impersonated write was associated with the subject, and the operator
  acted on their behalf; a recipe step ran as the `recipe_runner` principal for
  the version's accountable person, under a dispatch — named when the reader
  may read it, and one `:unreadable` gap when they may not. The person who
  caused the triggering event is never an agent of the step (ADR 0069).
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]
  import AshEnterprise.Test.Process.EvidenceChecks, only: [clinic!: 0]

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.{Definition, Dispatch, Subscription}
  alias AshEnterprise.Bpmn.Subscription.Authority
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Execution.Identity
  alias AshEnterprise.Flags
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Why
  alias AshEnterprise.Security.AgentStartGrant
  alias AshEnterprise.Test.AssistantFixtures, as: F

  @check_expiry """
  <?xml version="1.0" encoding="UTF-8"?>
  <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                     xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                     id="Definitions_provenance_check" targetNamespace="https://example.com/bpmn">
    <bpmn2:process id="Process_provenance_check" isExecutable="true">
      <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
      <bpmn2:serviceTask id="CheckExpiry" name="Check the licence expiry">
        <bpmn2:extensionElements><ash:taskConfig action="check_licence_expiry"/></bpmn2:extensionElements>
        <bpmn2:incoming>F1</bpmn2:incoming>
        <bpmn2:outgoing>F2</bpmn2:outgoing>
      </bpmn2:serviceTask>
      <bpmn2:endEvent id="End"><bpmn2:incoming>F2</bpmn2:incoming></bpmn2:endEvent>
      <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="CheckExpiry"/>
      <bpmn2:sequenceFlow id="F2" sourceRef="CheckExpiry" targetRef="End"/>
    </bpmn2:process>
  </bpmn2:definitions>
  """

  describe "impersonation" do
    # Action items are owner-only, so the subject, whose task it is, is the reader.
    test "the activity names the subject, and the operator acted on their behalf" do
      %{subject: subject, operator: operator, task: task} =
        impersonated!([
          {Task, :read, :basic},
          {EventLog, :read, :global},
          {AshEnterprise.Accounts.User, :read, :global}
        ])

      {:ok, %{explanation: explanation}} = explain(subject, "task", task.id, "title")

      associated = step(explanation, :was_associated_with)
      assert associated.agent_label == subject.email

      assert [behalf] = Enum.filter(explanation.steps, &(&1.relation == :acted_on_behalf_of))
      assert behalf.agent_label == operator.email
      assert behalf.on_behalf_of == subject.email
    end

    test "a reader who may not read users learns only that persons acted" do
      %{subject: subject, operator: operator, task: task} =
        impersonated!([{Task, :read, :basic}, {EventLog, :read, :global}])

      {:ok, %{explanation: explanation}} = explain(subject, "task", task.id, "title")

      assert [behalf] = Enum.filter(explanation.steps, &(&1.relation == :acted_on_behalf_of))
      assert behalf.agent_label == "a person"
      refute inspect(explanation) =~ operator.email
    end
  end

  # Gives the task to `member`, directly, so the recipe step's write stays the
  # newest that set its title.
  defp own!(task, member) do
    AshEnterprise.Repo.query!("UPDATE canonical_tasks SET owner_id = $1 WHERE id = $2", [
      Ecto.UUID.dump!(member.user.id),
      Ecto.UUID.dump!(task.id)
    ])
  end

  # The subject's task, written while an operator held the keyboard.
  defp impersonated!(subject_grants) do
    admin = tenant!()
    unique = System.unique_integer([:positive])

    subject = member!(admin, "Subject #{unique}", subject_grants)
    operator = member!(admin, "Operator #{unique}", [])

    actor = AshPlatform.Attribution.acting_as(subject.actor, operator.user.id)

    task =
      Task.capture!("Cover the desk #{unique}", %{},
        actor: actor,
        tenant: admin.tenant,
        authorize?: false
      )

    %{subject: subject, operator: operator, task: task}
  end

  describe "a recipe step" do
    setup do
      clinic = clinic!()
      admin = clinic.admin
      tenant = clinic.tenant
      unique = System.unique_integer([:positive])

      # The publisher is the version's accountable person; the administrator's
      # credential write is what caused the event, and is never authority.
      publisher =
        member!(admin, "Recipe publisher #{unique}", [
          {Subscription, :read, :global},
          {Subscription, :write, :global}
        ])

      key = "provenance-recipe-#{unique}"
      definition = Definition.create!(%{key: key, name: key, xml: @check_expiry}, system(tenant))
      assert definition.errors in [nil, []]
      Definition.publish!(definition, system(tenant))

      subscription =
        Subscription
        |> Ash.Changeset.for_create(
          :create,
          %{
            key: "provenance.recipe.#{unique}",
            match_resource: "AshEnterprise.Credentialing.Credential",
            match_action: :record,
            match_action_type: :create,
            process_key: key
          },
          system(tenant)
        )
        |> Ash.create!()
        |> Subscription.publish_granted!(actor: publisher.actor, tenant: tenant)

      # The triggering event, whose cause is the administrator.
      AshEnterprise.Credentialing.record_credential!(
        %{
          kind: :licence,
          number: "DEMO-RN-#{unique}",
          expires_on: Date.add(Date.utc_today(), 365),
          clinician_id: clinic.credential.clinician_id
        },
        actor: admin.actor,
        tenant: tenant
      )

      sweep!(tenant)

      assert [dispatch] =
               Dispatch
               |> Ash.Query.filter(status == :started)
               |> Ash.read!(authorize?: false, tenant: tenant)

      assert [grant] =
               AgentStartGrant
               |> Ash.Query.filter(agent_key == ^Authority.grant_key(subscription))
               |> Ash.read!(authorize?: false, tenant: tenant)

      # The write a recipe step makes: the runner principal, for the publisher,
      # under the dispatch and the grant it ran on.
      actor = recipe_actor(publisher, subscription, dispatch, grant, tenant)

      task =
        Task.capture!("Follow up the licence #{unique}", %{},
          actor: actor,
          tenant: tenant,
          authorize?: false
        )

      %{
        admin: admin,
        publisher: publisher,
        dispatch: dispatch,
        grant: grant,
        task: task
      }
    end

    test "a reader who may read the dispatch and the grant sees both", %{
      admin: admin,
      publisher: publisher,
      dispatch: dispatch,
      grant: grant,
      task: task
    } do
      reader =
        member!(admin, "Recipe reader #{System.unique_integer([:positive])}", [
          {Task, :read, :basic},
          {EventLog, :read, :global},
          {Dispatch, :read, :global},
          {AgentStartGrant, :read, :global},
          {AshEnterprise.Accounts.User, :read, :global}
        ])

      # Action items are owner-only: the step's task is given to whoever explains it.
      own!(task, reader)

      {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

      assert [behalf] = Enum.filter(explanation.steps, &(&1.relation == :acted_on_behalf_of))
      assert behalf.agent_label == "an automation principal (recipe_runner)"
      assert behalf.on_behalf_of == publisher.email
      assert behalf.activity == "dispatch:" <> to_string(dispatch.id)

      assert [used] = Enum.filter(explanation.steps, &(&1.relation == :used))
      assert used.entity.resource == "agent_start_grant"
      assert used.entity.id == grant.id
      assert used.activity == "dispatch:" <> to_string(dispatch.id)
      assert used.granularity == :record
      assert used.summary == "standing grant"

      # The person who caused the event is named nowhere (ADR 0069).
      refute inspect(explanation) =~ admin.email
      refute inspect(explanation) =~ admin.user.id
    end

    test "a reader who may read neither gets one unreadable gap and neither id", %{
      admin: admin,
      dispatch: dispatch,
      grant: grant,
      task: task
    } do
      reader =
        member!(admin, "Unreadable reader #{System.unique_integer([:positive])}", [
          {Task, :read, :basic},
          {EventLog, :read, :global}
        ])

      # Action items are owner-only: the step's task is given to whoever explains it.
      own!(task, reader)

      result = explain(reader, "task", task.id, "title")
      assert {:ok, %{explanation: explanation}} = result

      assert [gap] = Enum.filter(explanation.gaps, &(&1.kind == :unreadable))
      assert gap.of.attribute == "title"

      # One gap, and no identifier of either row anywhere in the answer.
      assert Enum.count(explanation.gaps, &(&1.kind == :unreadable)) == 1
      refute inspect(result) =~ to_string(dispatch.id)
      refute inspect(result) =~ to_string(grant.id)

      assert Enum.filter(explanation.steps, &(&1.relation == :acted_on_behalf_of)) != []

      assert Enum.filter(explanation.steps, &(&1.relation == :used)) == []
    end

    test "the rows carry on behalf of and the grant, on the page shape and the tool's", %{
      admin: admin,
      publisher: publisher,
      grant: grant,
      task: task
    } do
      Flags.set_flag!("ont_why", %{state: :on}, actor: admin.actor, tenant: admin.tenant)

      reader =
        member!(admin, "Rows reader #{System.unique_integer([:positive])}", [
          {Task, :read, :basic},
          {EventLog, :read, :global},
          {Dispatch, :read, :global},
          {AgentStartGrant, :read, :global},
          {AshEnterprise.Accounts.User, :read, :global}
        ])

      # Action items are owner-only: the step's task is given to whoever explains it.
      own!(task, reader)

      {:ok, %{explanation: explanation, correlation_ids: correlation_ids}} =
        explain(reader, "task", task.id, "title")

      rows = Why.rows(explanation, correlation_ids)

      assert %{on_behalf_of: behalf_of} =
               Enum.find(rows, &(&1.kind == :step and &1.relation == :acted_on_behalf_of))

      assert behalf_of == publisher.email

      assert %{from: used_from} = Enum.find(rows, &(&1.kind == :step and &1.relation == :used))
      assert used_from == "agent_start_grant:" <> to_string(grant.id)

      # The tool's rows carry the same, for the same reader, asked by an agent run on
      # the in-zone model (a caller outside the zone is told "a person").
      F.in_zone!()

      tool_rows =
        F.tool!(reader, :explain, %{address: "#{Provenance.base()}/task/#{task.id}#title"})

      assert %{"on_behalf_of" => ^behalf_of} =
               Enum.find(tool_rows, &(&1["kind"] == :acted_on_behalf_of))

      assert %{"from" => ^used_from} = Enum.find(tool_rows, &(&1["kind"] == :used))

      # The person who caused the event is named nowhere, in either surface's rows.
      refute inspect(explanation) =~ admin.email
      refute Jason.encode!(tool_rows) =~ admin.email
    end
  end

  # -- Helpers -------------------------------------------------------------

  defp explain(ctx, type, id, attribute) do
    Provenance.explain("#{Provenance.base()}/#{type}/#{id}##{attribute}",
      actor: ctx.actor,
      tenant: ctx.tenant
    )
  end

  defp step(explanation, relation), do: Enum.find(explanation.steps, &(&1.relation == relation))

  defp system(tenant), do: [actor: AshEnterprise.Platform.SystemActor.process(), tenant: tenant]

  # The trigger sweep, inline, as `AshEnterprise.Process.StandingGrantTest` runs it.
  defp sweep!(tenant) do
    inline = Application.get_env(:ash_bpmn, :oban_testing)
    Application.put_env(:ash_bpmn, :oban_testing, nil)

    try do
      AshBpmn.Triggers.SweepWorker.perform(%Oban.Job{args: %{"tenant" => tenant}})
    after
      Application.put_env(:ash_bpmn, :oban_testing, inline)
    end
  end

  # The actor a claim builds for a standing grant's step (ADR 0069): the
  # principal acting for the accountable person, its provenance fields naming
  # the dispatch, the event and the grant.
  defp recipe_actor(publisher, subscription, dispatch, grant, tenant) do
    {:ok, actor} =
      Identity.recipe_actor(publisher.user.id, Authority.grant_key(subscription), tenant, %{
        dispatch_id: dispatch.id,
        event_id: dispatch.event_id,
        grant_id: grant.id
      })

    actor
  end
end
