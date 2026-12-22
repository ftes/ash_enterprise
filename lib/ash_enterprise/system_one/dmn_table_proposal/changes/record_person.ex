defmodule AshEnterprise.SystemOne.DmnTableProposal.Changes.RecordPerson do
  @moduledoc """
  Stamps who decided, as `AshEnterprise.Execution.Approver` reads authorship:
  the acting person, or the approver of the invocation when an agent's
  request was approved by someone else. Used by `reject` (to
  `:rejected_by`); `activate` stamps through `SaveDraftDefinition`.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Execution.Approver

  @impl true
  def change(changeset, opts, context) do
    field = Keyword.fetch!(opts, :to)

    Ash.Changeset.before_action(changeset, fn changeset ->
      Ash.Changeset.force_change_attribute(
        changeset,
        field,
        Approver.email(changeset.context[:ash_agent], context.actor, changeset.tenant)
      )
    end)
  end
end
