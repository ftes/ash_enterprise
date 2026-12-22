defmodule Battery.Operations.Live do
  @moduledoc """
  What this reference host stamps on a declared operation it calls for live work: the `:live`
  execution context, in the action's context (`AshOperations.ExecutionContext`). A call that
  states no context is refused, never assumed live, so every call site that is live work says
  so, and `Battery.Operations.Live.opts/1` is how.
  """

  @doc "`opts` with `execution_context: :live` in the action context."
  @spec opts(keyword()) :: keyword()
  def opts(opts) when is_list(opts) do
    Keyword.update(opts, :context, %{execution_context: :live}, fn
      %{} = context -> Map.put(context, :execution_context, :live)
      _other -> %{execution_context: :live}
    end)
  end
end
