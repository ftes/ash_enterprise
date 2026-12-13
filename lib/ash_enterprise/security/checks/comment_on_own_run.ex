defmodule AshEnterprise.Security.Checks.CommentOnOwnRun do
  @moduledoc """
  A grant path for what others said about a person's run: **a run you started lets you read
  every comment on it**, whoever wrote it.

  On `AshEnterprise.Execution.Comment`, reads only. A comment is owned by its author, so
  without this the person whose run it is would not know that anyone had commented.

  ## Never queries

  The grant is a filter on the comment's run, with the actor's id from the precomputed
  `AshEnterprise.Security.ActorContext`.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Security.ActorContext

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(_opts), do: "the record is about a run the actor started"

  @impl true
  def filter(actor, authorizer, _opts) do
    context = ActorContext.for_actor(actor)

    cond do
      context.system? -> false
      is_nil(context.user_id) -> false
      authorizer.action.type == :read -> expr(run.owner_id == ^context.user_id)
      true -> false
    end
  end
end
