defmodule AshEnterprise.Security.Checks.AgentDelegation do
  @moduledoc """
  A grant path for agent runs: **an agent may ask to give a part of its task to another
  agent** when it runs as an automation principal acting for a person
  (`AshAgent.Delegation`, ADR 0056). An agent that runs as the person who started it
  comes in by `self_service:` instead, which admits no principal.

  It admits the one action, `delegate`, and only to ask. What a call may start is decided
  where it runs: the action refuses a call the run itself did not make, the person needs
  the other agent's start grant (`AshEnterprise.Execution.Identity`), and the child has
  no tool, budget or scope its parent does not have. Which agents hold the tool at all is
  decided when a version is published, by two people.

  False for a system context, for a principal acting for nobody, and for a call in
  another tenant than the principal's.

  ## Never queries

  The principal, its person and its tenant are in the context built for the request.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Security.ActorContext

  @impl true
  def describe(_opts), do: "the actor is an agent acting for a person, asking to delegate"

  @impl true
  def filter(actor, %{action: %{name: :delegate, type: :action}} = authorizer, _opts) do
    context = ActorContext.for_actor(actor)

    not context.system? and not is_nil(context.automation) and not is_nil(context.user_id) and
      not is_nil(context.organization_id) and tenant(authorizer) == context.organization_id
  end

  def filter(_actor, _authorizer, _opts), do: false

  defp tenant(%{subject: %{to_tenant: tenant}}) when not is_nil(tenant), do: tenant
  defp tenant(%{subject: %{tenant: tenant}}), do: tenant
  defp tenant(_authorizer), do: nil
end
