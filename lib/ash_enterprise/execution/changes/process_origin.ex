defmodule AshEnterprise.Execution.Changes.ProcessOrigin do
  @moduledoc """
  A run a process started names the instance that started it. The process engine's task
  (`AshEnterprise.Process.AgentRuns`) hands it over in the changeset context as
  `process_instance_id`; no caller can set it as an input.

  A run another run started (`AshAgent.Delegation`) names its parent's instance, so a
  process that is cancelled takes the whole tree with it, and the record shows what the
  process set in motion.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    case origin(changeset.context) do
      nil -> changeset
      id -> Ash.Changeset.force_change_attribute(changeset, :process_instance_id, id)
    end
  end

  defp origin(%{ash_agent_delegation: %{parent: parent}}), do: parent.process_instance_id
  defp origin(context), do: Map.get(context, :process_instance_id)
end
