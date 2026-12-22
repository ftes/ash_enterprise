defmodule AshEnterprise.Integration.OperationsLiveOptsTest do
  @moduledoc """
  The live seam states `:live` only where the call did not state a context (ADR 0080).
  A non-live or unreadable context a caller supplies is preserved, so the operation
  refuses it; this seam never promotes it.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Integration.Operations.Live

  test "no context: :live is added wherever it is absent" do
    assert Live.opts([]) == [context: %{execution_context: :live}]

    assert Live.opts(context: %{other: :kept}) == [
             context: %{other: :kept, execution_context: :live}
           ]
  end

  test "a supplied non-live or unreadable context is preserved, never promoted" do
    for context <- [
          :scenario,
          :eval,
          :shadow,
          "shadow",
          "live",
          :sandbox,
          %Ash.NotLoaded{field: :execution_context}
        ] do
      opts = Live.opts(context: %{other: :kept, execution_context: context})

      assert opts[:context][:execution_context] == context
      assert opts[:context][:other] == :kept
    end
  end

  test "a present context that is not a map is preserved, not replaced by live" do
    for context <- [nil, [execution_context: :scenario], "scenario"] do
      assert Live.opts(context: context) == [context: context]
    end
  end
end
