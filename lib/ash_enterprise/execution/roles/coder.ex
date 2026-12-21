defmodule AshEnterprise.Execution.Roles.Coder do
  @moduledoc """
  The `coder` role as an agent declared in code (ADR 0056): its instructions are
  `AshAgent.Roles.instructions(:coder)`, with their `{{variable}}` placeholders, so a run (or a
  child started with `delegate`) supplies the values in its `variables`.

  It holds no tools yet. A tool is added where a caller needs it, and a child may use only what
  its parent has (ADR 0056).
  """

  use AshAgent.Roles.Agent,
    role: :coder,
    key: "execution.role.coder",
    model_profile: "in_zone_generative"
end
