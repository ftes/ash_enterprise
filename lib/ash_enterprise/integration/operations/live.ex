defmodule AshEnterprise.Integration.Operations.Live do
  @moduledoc """
  The execution context this application stamps on a declared operation it calls for live work
  (ADR 0080, decision 5; `AshOperations.ExecutionContext`).

  A declared operation reaches its provider only in `:live`, and a call that states no context is
  refused, never assumed live. The call sites here are the places live work leaves the
  application: the governed registry activation and its reconcile read, the webhook follow-up
  read, and an outbound delivery. Each is run by the application's own machinery (an executor, a
  job), never by a scenario, an evaluation or a request that carries the context in its input, so
  each states `:live` where the work starts and the context is never taken from a caller.

  `opts/1` adds it to the options of a call, keeping any other action context the call carries.
  A context the caller already supplied is kept, never promoted: a non-live or unreadable value
  stays what it is, so the operation refuses it instead of the seam making it live.
  """

  @doc """
  `opts` with `execution_context: :live` in the action context, unless the call supplied one.
  """
  @spec opts(keyword()) :: keyword()
  def opts(opts) when is_list(opts) do
    case Keyword.fetch(opts, :context) do
      {:ok, %{} = context} ->
        if supplied?(context),
          do: opts,
          else: Keyword.put(opts, :context, Map.put(context, :execution_context, :live))

      {:ok, _present_not_a_map} ->
        opts

      :error ->
        Keyword.put(opts, :context, %{execution_context: :live})
    end
  end

  # A non-nil value is the caller's, even one that does not cast: the operation refuses an
  # unknown context itself, and preserving it is how this seam never raises a known non-live.
  defp supplied?(context), do: not is_nil(Map.get(context, :execution_context))
end
