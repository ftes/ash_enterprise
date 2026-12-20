defmodule AshEnterprise.Execution.Roles.Verifier do
  @moduledoc """
  The `verifier` role as an agent declared in code (ADR 0056): its instructions are
  `AshAgent.Roles.instructions(:verifier)`, with their `{{variable}}` placeholders, so a run (or a
  child started with `delegate`) supplies the values in its `variables`.

  It holds no tools yet. A tool is added where a caller needs it, and a child may use only what
  its parent has (ADR 0056).
  """

  use AshAgent.Agent,
    key: "execution.role.verifier",
    instructions: AshAgent.Roles.instructions(:verifier),
    model_profile: "in_zone_generative",
    tools: [],
    limits: [
      max_steps: 6,
      max_tool_calls: 20,
      deadline: [hours: 3],
      token_budget: 30_000,
      max_repairs: 1
    ],
    output_type: :string

  @doc "The agent's key."
  @spec key() :: String.t()
  def key, do: "execution.role.verifier"
end
