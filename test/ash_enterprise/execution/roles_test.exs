defmodule AshEnterprise.Execution.RolesTest do
  @moduledoc """
  The four roles as agents declared in code: the instructions are the package's, with their
  variables, and each registers as a version a tenant can fork.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.AssistantFixtures, only: [tenant!: 0]

  alias AshAgent.AgentVersion.Definition
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Roles

  test "each role's agent carries the package's instructions and declares its variables" do
    for role <- AshAgent.Roles.roles() do
      declaration = Roles.agent(role).__agent__()

      assert declaration.instructions == AshAgent.Roles.instructions(role)
      assert Definition.variables(declaration.instructions) == AshAgent.Roles.variables(role)
      assert Roles.role(declaration.key) == role
    end
  end

  test "keys are distinct and an unknown key is no role" do
    keys = Enum.map(Roles.agents(), & &1.key())

    assert keys == Enum.uniq(keys)
    assert Roles.role("execution.role.nobody") == nil
  end

  test "each role registers as a version whose instructions keep their variables" do
    %{actor: actor, tenant: tenant} = tenant!()

    for agent <- Roles.agents() do
      version = Execution.register_agent_from_code!(agent, actor: actor, tenant: tenant)

      assert version.key == agent.key()

      assert Definition.variables(version.instructions) ==
               Definition.variables(agent.__agent__().instructions)
    end
  end
end
