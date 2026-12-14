defmodule AshEnterprise.Process.RetryInstanceTest do
  @moduledoc """
  `AshBpmn.retry_instance/2` is the operator's remedy once somebody has changed what a
  failed service task's answer depends on. A governed task asks for its answer under the
  engine's invocation key, which a retry keeps; the host must not answer the operator's
  retry with the failure the earlier attempt recorded.

  A retry also goes on with what a person decided before the step that failed. The engine
  carries a task's outcome to the next node in that node's job, so a retry, which makes a job
  of its own, has to find it again: the diagram's default flow is the other answer.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  @moduletag evidence: true

  import AshEnterprise.Test.Process.EvidenceChecks

  require Ash.Query

  alias AshBpmn.Runtime.AdvanceWorker
  alias AshEnterprise.Bpmn.{HumanTask, Token}
  alias AshEnterprise.Platform.SystemActor

  @check_documents """
  <?xml version="1.0" encoding="UTF-8"?>
  <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                     xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                     id="Definitions_retry_documents"
                     targetNamespace="https://github.com/lukegalea/ash_bpmn/ns">
    <bpmn2:process id="Process_retry_documents" name="Check the documents" isExecutable="true">
      <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
      <bpmn2:serviceTask id="CheckDocuments" name="Check the licence documents">
        <bpmn2:extensionElements>
          <ash:taskConfig action="check_licence_documents"/>
        </bpmn2:extensionElements>
        <bpmn2:incoming>F1</bpmn2:incoming>
        <bpmn2:outgoing>F2</bpmn2:outgoing>
      </bpmn2:serviceTask>
      <bpmn2:endEvent id="End"><bpmn2:incoming>F2</bpmn2:incoming></bpmn2:endEvent>
      <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="CheckDocuments"/>
      <bpmn2:sequenceFlow id="F2" sourceRef="CheckDocuments" targetRef="End"/>
    </bpmn2:process>
  </bpmn2:definitions>
  """

  # Rejected unless the person says otherwise.
  @review """
  <?xml version="1.0" encoding="UTF-8"?>
  <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                     xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
                     xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                     id="Definitions_retry_review"
                     targetNamespace="https://github.com/lukegalea/ash_bpmn/ns">
    <bpmn2:process id="Process_retry_review" name="Review the licence" isExecutable="true">
      <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
      <bpmn2:userTask id="Review" name="Review">
        <bpmn2:extensionElements>
          <ash:taskConfig>
            <ash:candidates><ash:candidate kind="role" of="Administrator"/></ash:candidates>
            <ash:outcomes>
              <ash:outcome name="approved"/>
              <ash:outcome name="rejected"/>
            </ash:outcomes>
          </ash:taskConfig>
        </bpmn2:extensionElements>
        <bpmn2:incoming>F1</bpmn2:incoming>
        <bpmn2:outgoing>F2</bpmn2:outgoing>
      </bpmn2:userTask>
      <bpmn2:exclusiveGateway id="Decide" name="Approved?" default="F4">
        <bpmn2:incoming>F2</bpmn2:incoming>
        <bpmn2:outgoing>F3</bpmn2:outgoing>
        <bpmn2:outgoing>F4</bpmn2:outgoing>
      </bpmn2:exclusiveGateway>
      <bpmn2:endEvent id="Approved"><bpmn2:incoming>F3</bpmn2:incoming></bpmn2:endEvent>
      <bpmn2:endEvent id="Rejected"><bpmn2:incoming>F4</bpmn2:incoming></bpmn2:endEvent>
      <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="Review"/>
      <bpmn2:sequenceFlow id="F2" sourceRef="Review" targetRef="Decide"/>
      <bpmn2:sequenceFlow id="F3" sourceRef="Decide" targetRef="Approved">
        <bpmn2:conditionExpression xsi:type="bpmn2:tFormalExpression" language="feel">task.outcome = "approved"</bpmn2:conditionExpression>
      </bpmn2:sequenceFlow>
      <bpmn2:sequenceFlow id="F4" sourceRef="Decide" targetRef="Rejected"/>
    </bpmn2:process>
  </bpmn2:definitions>
  """

  setup do
    clinic = clinic!()
    %{clinic: clinic, definition: publish!(clinic, @check_documents)}
  end

  test "an operator's retry asks again once what the answer depends on has changed", %{
    clinic: clinic,
    definition: definition
  } do
    # No document is filed: the check refuses, and the instance fails.
    start!(clinic, definition)
    instance = instance!(clinic, definition)
    assert instance.status == :failed
    assert [%{status: :failed, error_code: "licence_document_missing"}] = invocations(clinic)

    file_document!(clinic, :certificate)

    assert {:ok, _} = AshBpmn.retry_instance(instance, tenant: clinic.tenant, authorize?: false)

    assert instance!(clinic, definition).status == :completed

    # The refusal stays on record; the retry is its own invocation under its own key.
    assert [refused, answered] = invocations(clinic)
    assert {refused.status, answered.status} == {:failed, :succeeded}
    assert refused.invocation_key != answered.invocation_key
  end

  test "an Oban retry of the same attempt still gets the recorded answer", %{
    clinic: clinic,
    definition: definition
  } do
    start!(clinic, definition)
    instance = instance!(clinic, definition)
    [token] = tokens_at(clinic, instance, "CheckDocuments")

    file_document!(clinic, :certificate)

    # A redelivery of the failing attempt (the budget is kept: attempt 2) is not a retry.
    AdvanceWorker.perform(retry_job(clinic, instance, token, 2))
    assert [%{status: :failed}] = invocations(clinic)
  end

  describe "a gateway that failed after a person decided" do
    setup %{clinic: clinic} do
      definition = publish!(clinic, @review)
      start!(clinic, definition)
      %{review: definition, instance: instance!(clinic, definition)}
    end

    test "is retried down the flow the person chose, not the default",
         %{clinic: clinic, review: definition, instance: instance} do
      decided_then_failed!(clinic, instance, "approved")
      assert instance!(clinic, definition).status == :failed

      assert {:ok, %{status: :completed}} = retry(clinic, instance!(clinic, definition))

      assert [_approved] = tokens_at(clinic, instance, "Approved")
      assert tokens_at(clinic, instance, "Rejected") == []
    end

    test "is not retried, and nothing changes, when no record says what they decided",
         %{clinic: clinic, review: definition, instance: instance} do
      token = decided_then_failed!(clinic, instance, "approved")

      # A token made before tokens named the one they came from, its first job pruned.
      AshEnterprise.Repo.query!(
        "UPDATE bpmn_tokens SET parent_token_id = NULL WHERE id = $1",
        [Ecto.UUID.dump!(token.id)]
      )

      AshEnterprise.Repo.delete_all(Oban.Job)

      assert {:error, message} = retry(clinic, instance!(clinic, definition))
      assert message =~ "Decide comes after a human task"

      assert instance!(clinic, definition).status == :failed
      assert [%{status: :dead}] = tokens_at(clinic, instance, "Decide")
      assert AshEnterprise.Repo.aggregate(Oban.Job, :count) == 0
    end
  end

  defp retry(clinic, instance),
    do: AshBpmn.retry_instance(instance, tenant: clinic.tenant, actor: SystemActor.process())

  # The administrator decides, and the gateway's job then finds its attempts spent, as after
  # workers that died in it. The job is a real one, which inline mode never leaves behind.
  defp decided_then_failed!(clinic, instance, outcome) do
    [task] =
      HumanTask
      |> Ash.Query.filter(instance_id == ^instance.id)
      |> Ash.read!(tenant: clinic.tenant, authorize?: false)

    Application.put_env(:ash_bpmn, :oban_testing, nil)

    try do
      AshBpmn.complete_task!(task,
        outcome: outcome,
        actor: clinic.admin.user,
        tenant: clinic.tenant
      )

      [token] = tokens_at(clinic, instance, "Decide")

      AshEnterprise.Repo.query!("UPDATE bpmn_tokens SET attempts = $1 WHERE id = $2", [
        AshBpmn.Config.max_attempts(),
        Ecto.UUID.dump!(token.id)
      ])

      assert [job] = all_enqueued(worker: AdvanceWorker)
      assert {:ok, _} = perform_job(AdvanceWorker, job.args)
      assert Ash.get!(Token, token.id, tenant: clinic.tenant, authorize?: false).status == :dead
      token
    after
      Application.put_env(:ash_bpmn, :oban_testing, :inline)
    end
  end
end
