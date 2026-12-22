defmodule AshEnterprise.Execution.Changes.CommentSubject do
  @moduledoc """
  What an `AshEnterprise.Execution.Comment` is on: exactly one of a step and a symbol id.

  A step is read as the person commenting, so one they cannot read is refused as if it did
  not exist, and its run becomes the comment's. It runs in `change/3`, before
  `AshEnterprise.Execution.Changes.SealingScope` finds the run's scope to seal the text under.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Execution.Step

  @impl true
  def change(changeset, _opts, context) do
    case {Ash.Changeset.get_attribute(changeset, :step_id),
          Ash.Changeset.get_attribute(changeset, :symbol_id)} do
      {nil, nil} ->
        refuse(changeset, "a comment is on a step or on a symbol")

      {nil, _symbol} ->
        changeset

      {step_id, nil} ->
        on_step(changeset, step_id, context)

      {_step, _symbol} ->
        refuse(changeset, "a comment is on a step or on a symbol, and not both")
    end
  end

  defp on_step(changeset, step_id, context) do
    opts = context |> Ash.Context.to_opts() |> Keyword.put(:tenant, changeset.tenant)

    case Ash.get(Step, step_id, opts) do
      {:ok, step} -> Ash.Changeset.force_change_attribute(changeset, :run_id, step.run_id)
      {:error, _not_readable} -> refuse(changeset, "no step you can read has this id")
    end
  end

  defp refuse(changeset, message),
    do: Ash.Changeset.add_error(changeset, field: :step_id, message: message)
end
