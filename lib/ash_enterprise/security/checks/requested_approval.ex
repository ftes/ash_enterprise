defmodule AshEnterprise.Security.Checks.RequestedApproval do
  @moduledoc """
  A grant path for human tasks: **asking for something lets you see the approval
  it waits on.** A person may read the approval task of an invocation they
  requested (its `owner_id`), so they can find their own waiting request and read
  why it waits (`AshEnterprise.Execution.Approval.standing/3`), even where four
  eyes leaves them out of its candidates.

  While it waits only: once decided, its packet is read as before, by whoever's
  grants reach it. No decision: deciding stays the candidates' (`TaskCandidacy`, and the
  engine's candidacy check behind every door), so this widens what a requester
  sees of their own request and nothing about who decides it.

  The acts the resource lists in `acts:` (`HumanTask.cancel_request`, withdrawing
  the request) pass for a person. A generic action names no row, so the grant
  cannot be narrower than that; the act reads its task as the actor through
  `:requested_by_me` and cancels through `Intervention.cancel`, whose own grants
  decide, so passing here is never enough on its own to cancel anything.

  False for system contexts, for a context with no person, and for an automation
  principal: the person an automation acts for reads their requests as
  themselves.

  ## Never queries

  The filter is an `exists` over the task's `requested_invocation` with the
  actor's precomputed `user_id`, part of the read's own query, as
  `InvocationApprovalCandidacy` does in the other direction.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Security.ActorContext

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @subject_type "Elixir.AshEnterprise.Execution.Invocation"

  @impl true
  def describe(opts) do
    case Keyword.get(opts, :acts, []) do
      [] ->
        "the task is the waiting approval of an invocation the actor requested"

      acts ->
        "the task is the waiting approval of an invocation the actor requested; " <>
          "#{Enum.map_join(acts, ", ", &inspect/1)} for a person"
    end
  end

  @impl true
  def filter(actor, authorizer, opts) do
    context = ActorContext.for_actor(actor)

    if person?(context), do: grant(context.user_id, authorizer.action, opts), else: false
  end

  # Only a signed-in person, not the system and not an automation, is granted.
  defp person?(context),
    do: context.system? != true and not is_nil(context.user_id) and is_nil(context.automation)

  defp grant(user_id, %{type: :read}, _opts) do
    key = Approval.key()

    expr(
      node_id == ^key and subject_type == ^@subject_type and status in [:open, :claimed] and
        exists(requested_invocation, owner_id == ^user_id)
    )
  end

  defp grant(_user_id, %{type: :action, name: name}, opts),
    do: name in Keyword.get(opts, :acts, [])

  defp grant(_user_id, _action, _opts), do: false
end
