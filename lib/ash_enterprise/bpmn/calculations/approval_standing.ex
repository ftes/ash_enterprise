defmodule AshEnterprise.Bpmn.Calculations.ApprovalStanding do
  @moduledoc """
  Where the reader stands on an invocation's approval task:
  `AshEnterprise.Execution.Approval.standing/3` for the actor the read runs as, the
  same rule and candidacy the decision uses. Nil on every other task, and for a
  reader who is not a person.

  The tasks' invocations are read in one query per batch, as the system in the
  reader's tenant: the reader already reads these tasks, and the standing says only
  who may decide them, which is what the approval surface explains
  (`AshEnterprise.Bpmn.Calculations.StandingWords`).
  """

  use Ash.Resource.Calculation

  require Ash.Query

  alias AshEnterprise.Execution.{Approval, Invocation}

  @invocation "Elixir.AshEnterprise.Execution.Invocation"

  @impl true
  def load(_query, _opts, _context),
    do: [
      :id,
      :node_id,
      :subject_type,
      :subject_id,
      :status,
      :assignee_type,
      :assignee_id,
      :excluded_principal_ids,
      :organization_id
    ]

  @impl true
  def calculate(tasks, _opts, context) do
    reader = reader_id(context.actor)
    invocations = invocations(tasks, reader)

    {:ok,
     Enum.map(tasks, fn task ->
       with true <- approval?(task),
            %Invocation{} = invocation <- Map.get(invocations, task.subject_id) do
         Approval.standing(invocation, task, reader)
       else
         _not_an_approval -> nil
       end
     end)}
  end

  defp approval?(task), do: task.subject_type == @invocation and task.node_id == Approval.key()

  defp invocations(_tasks, nil), do: %{}

  defp invocations(tasks, _reader) do
    tasks
    |> Enum.filter(&approval?/1)
    |> Enum.group_by(& &1.organization_id, & &1.subject_id)
    |> Enum.flat_map(fn {tenant, ids} ->
      Invocation
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!(authorize?: false, tenant: tenant)
    end)
    |> Map.new(&{&1.id, &1})
  end

  # A person reads standing; a system actor or an automation principal decides
  # nothing here and gets none.
  defp reader_id(%{id: id} = actor) when is_binary(id) do
    context = AshEnterprise.Security.ActorContext.for_actor(actor)
    if context.system? or not is_nil(context.automation), do: nil, else: id
  end

  defp reader_id(_actor), do: nil
end
