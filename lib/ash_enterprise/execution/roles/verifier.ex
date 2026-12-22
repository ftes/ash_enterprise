defmodule AshEnterprise.Execution.Roles.Verifier do
  @moduledoc """
  The `verifier` role as an agent declared in code (ADR 0056): its instructions are
  `AshAgent.Roles.instructions(:verifier)`, with their `{{variable}}` placeholders, so a run (or a
  child started with `delegate`) supplies the values in its `variables`.

  It holds no tools yet. A tool is added where a caller needs it, and a child may use only what
  its parent has (ADR 0056).
  """

  use AshAgent.Roles.Agent,
    role: :verifier,
    key: "execution.role.verifier",
    model_profile: "in_zone_generative"
end
