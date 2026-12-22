defmodule AshEnterprise.SystemOne.DmnTableProposal.Changes.SaveDraftDefinition do
  @moduledoc """
  A person adopts an induced artifact (`DmnTableProposal.activate`): the XML
  is saved as the decision key's draft `Definition` in the proposal's own
  tenant, and the person — the approver when an agent's request was approved
  by someone else (`AshEnterprise.Execution.Approver`) — is stamped as the
  author of record.

  Nothing publishes. The draft flows to the existing gates: band-table keys
  are certified and published through `CertifyAndPublish`, whose verifier
  refuses when an unpublished draft already exists — the same refusal this
  change makes, so two competing drafts can never exist.

  The draft is created inside the activation's transaction: a refusal leaves
  the proposal proposed and saves nothing.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Execution.Approver

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, &save_draft(&1, context))
  end

  defp save_draft(changeset, context) do
    proposal = changeset.data

    with {:ok, nil} <- existing_draft(proposal.decision_key, changeset.tenant),
         {:ok, _draft} <-
           Definition.create(
             %{key: proposal.decision_key, name: proposal.name, xml: proposal.xml},
             authorize?: false,
             tenant: changeset.tenant
           ) do
      Ash.Changeset.force_change_attribute(
        changeset,
        :activated_by,
        Approver.email(changeset.context[:ash_agent], context.actor, changeset.tenant)
      )
    else
      {:ok, _draft} ->
        Ash.Changeset.add_error(changeset,
          field: :decision_key,
          message:
            "an unpublished draft already exists for #{proposal.decision_key}; " <>
              "publish or discard it first"
        )

      {:error, error} ->
        Ash.Changeset.add_error(changeset, error)
    end
  end

  defp existing_draft(key, tenant) do
    Definition
    |> Ash.Query.filter(key == ^key and status == :draft)
    |> Ash.read_one(authorize?: false, tenant: tenant)
  end
end
