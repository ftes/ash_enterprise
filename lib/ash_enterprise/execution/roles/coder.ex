defmodule AshEnterprise.Execution.Roles.Coder do
  @moduledoc """
  The `coder` role as an agent declared in code (ADR 0056): its instructions are
  `AshAgent.Roles.instructions(:coder)`, with their `{{variable}}` placeholders, so a run (or a
  child started with `delegate`) supplies the values in its `variables`.

  It holds no tools yet. A tool is added where a caller needs it, and a child may use only what
  its parent has (ADR 0056).
  """

  use AshAgent.Agent,
    key: "execution.role.coder",
    instructions: AshAgent.Roles.instructions(:coder),
    model_profile: "in_zone_generative",
    tools: [],
    limits: [
      max_steps: 12,
      max_tool_calls: 40,
      deadline: [hours: 3],
      token_budget: 60_000,
      max_repairs: 1
    ],
    output_type: :string

  @doc "The agent's key."
  @spec key() :: String.t()
  def key, do: "execution.role.coder"
end
