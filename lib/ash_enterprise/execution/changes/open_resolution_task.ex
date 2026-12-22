defmodule AshEnterprise.Execution.Changes.OpenResolutionTask do
  @moduledoc """
  On `request_resolution`: opens the standalone task a person settles the invocation's
  unknown outcome with (`AshEnterprise.Execution.Resolution`), in the same transaction.

  It delegates to `AshBpmn.Changes.RequireApproval`, the engine's standalone-task change
  (spike S6), with the static key `"invocation.resolution"`: one live task per row and
  key, which the engine's partial unique index enforces. The candidates are the
  tenant's administrators. Nobody is excluded: settling what happened is a matter of
  fact, not a second pair of eyes on a request, and the requester may be the one who
  can check it. No `on_complete`: the `:apply_resolution` trigger applies the decision.

  It is due in a day. Its candidates are reminded then, and after three days their managers
  are added, or the operators when they have none
  (`AshEnterprise.Process.AssignmentResolver.escalate/2`); an escalation that reaches nobody
  is a finding. It never expires: only an answer says what happened. When the outside system
  answers first, `AshEnterprise.Execution.Changes.WithdrawResolutionTask` takes it back.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Execution.Resolution

  @impl true
  def change(changeset, _opts, context) do
    Ash.Resource.Change.change(
      AshBpmn.Changes.RequireApproval,
      changeset,
      [
        key: Resolution.key(),
        name: "Settle an invocation whose outcome is unknown",
        outcomes: [:succeeded, :failed, :retry],
        candidates: [%{"kind" => "role", "of" => "Administrator"}],
        due_in: [hours: 24],
        remind_in: [hours: 24],
        escalate_in: [hours: 72]
      ],
      context
    )
  end
end
