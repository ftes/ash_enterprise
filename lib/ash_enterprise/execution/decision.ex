defmodule AshEnterprise.Execution.Decision do
  @moduledoc """
  Applies the decision on an invocation that waited for approval, in the process that has
  just taken it.

  The `:apply_decision` trigger's sweep looks for decided rows every minute, so it can
  apply the same decision at the same moment. One of the two writes lands; the other finds
  the row changed. `apply_now/2` answers with the row either way: a decision another worker
  applied is applied.
  """

  alias AshEnterprise.Execution

  @doc """
  Applies the decision on `row` with the job runner's `opts` and returns the row, or the
  row as it stands when another worker applied the decision first.
  """
  @spec apply_now(Ash.Resource.record(), keyword()) ::
          {:ok, Ash.Resource.record()} | {:error, term()}
  def apply_now(row, opts) do
    with {:error, error} <- Execution.apply_invocation_decision(row, opts) do
      case stale?(error) && Execution.get_invocation(row.id, opts) do
        {:ok, %{status: status} = applied} when status != :awaiting_approval -> {:ok, applied}
        _not_applied -> {:error, error}
      end
    end
  end

  defp stale?(%Ash.Error.Changes.StaleRecord{}), do: true
  defp stale?(%{errors: errors}) when is_list(errors), do: Enum.any?(errors, &stale?/1)
  defp stale?(_error), do: false
end
