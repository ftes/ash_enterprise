defmodule AshEnterprise.Bpmn.Actions.CancelRequest do
  @moduledoc """
  `HumanTask.cancel_request`: a requester withdraws a request of theirs that still
  waits on an approval, from the approval task (the approvals surface's "Requested by
  me", one or many at once). The act is the recovery surface's own:
  `AshEnterprise.Execution.Intervention`'s `cancel`, run as them, which cancels the
  invocation through `Invocation.request_cancel` (the grant union decides) and records
  who cancelled it and why in the same transaction. So nothing here decides who may
  cancel: a requester whose grants do not reach `request_cancel` is refused, as they are
  on the recovery page.

  The task is read as the person through `HumanTask.requested_by_me` first, so only an
  approval task of an invocation they asked for, still waiting, is withdrawn here.
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias AshEnterprise.Bpmn.{HumanTask, Outcomes}
  alias AshEnterprise.Execution

  @impl true
  def run(input, _opts, context) do
    opts = Ash.Context.to_opts(context)
    %{record_id: id, reason: reason} = input.arguments

    with {:ok, task} <- waiting_request(id, opts),
         {:ok, _intervention} <- Execution.cancel_invocation(task.subject_id, reason, opts) do
      {:ok, "Cancelled — #{task.name}."}
    else
      {:error, error} -> {:error, Outcomes.refusal(error, :record_id)}
    end
  end

  defp waiting_request(id, opts) do
    HumanTask
    |> Ash.Query.for_read(:requested_by_me, %{}, opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one()
    |> case do
      {:ok, %HumanTask{} = task} -> {:ok, task}
      {:ok, nil} -> {:error, "is not a request of yours that still waits on a decision"}
      {:error, error} -> {:error, error}
    end
  end
end
