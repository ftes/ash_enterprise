defmodule AshEnterprise.Execution.Roles do
  @moduledoc """
  The four roles of work split across runs (`AshAgent.Roles`) as agents declared in code:
  `planner`, `coder`, `reviewer` and `verifier`. Each is registered like any agent
  (`AshEnterprise.Execution.register_agent_from_code/2`) and published by a tenant under the
  usual approval; this module only lists them.
  """

  alias AshEnterprise.Execution.Roles.{Coder, Planner, Reviewer, Verifier}

  @agents %{planner: Planner, coder: Coder, reviewer: Reviewer, verifier: Verifier}

  @doc "The agent module of `role`."
  @spec agent(AshAgent.Roles.role()) :: module()
  def agent(role) when is_map_key(@agents, role), do: Map.fetch!(@agents, role)

  @doc "The agent modules, in the order work passes through the roles."
  @spec agents() :: [module()]
  def agents, do: Enum.map(AshAgent.Roles.roles(), &agent/1)

  @doc "The role whose agent has `key`, or `nil`."
  @spec role(String.t()) :: AshAgent.Roles.role() | nil
  def role(key) do
    Enum.find(AshAgent.Roles.roles(), fn role -> agent(role).key() == key end)
  end
end
