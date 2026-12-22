defmodule AshEnterprise.Execution.Changes.ByAPerson do
  @moduledoc """
  Refuses an act that is not a person acting as themselves, whatever authority it carries: an
  automation principal, even one acting for a person, and a call from inside an agent's work,
  whoever that work runs as (`AshAgent.Mission.Person`).

  `human_only` (ADR 0059) keeps the system actors and the engines out. An agent that executes
  as the person who started it holds that person's grants, and this is what tells the two
  apart. `act` names the act in the refusal.
  """

  use Ash.Resource.Change

  alias AshAgent.Mission.Person
  alias AshEnterprise.Execution.Identity

  @impl true
  def init(opts) do
    if is_binary(opts[:act]), do: {:ok, opts}, else: {:error, "act must name the act"}
  end

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      Person.require(changeset, Identity, context, opts[:act], fn changeset, _person ->
        changeset
      end)
    end)
  end
end
