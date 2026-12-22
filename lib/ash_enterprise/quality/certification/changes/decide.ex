defmodule AshEnterprise.Quality.Certification.Changes.Decide do
  @moduledoc """
  A QA person's decision on a review item (`admit`, `reject`, `cannot_tell`, which say
  `"supports"`, `"contradicts"` and `"insufficient"`). Before it is written, the item's
  candidate is locked and the decision checked by `AshAcceptance.Review.check_decision/3`:
  the person holds the QA role, signing has not started, the candidate verifies, the
  decision was made on this candidate and tree and on the item's evidence as it stands,
  and the item is not decided yet. A candidate a newer one superseded takes no decision:
  a decision on it is stale.

  `candidate_digest`, `tree_id` and `item_digest` are what the person was shown; a caller
  that does not give them was shown the item as stored.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Quality.Certification
  alias AshEnterprise.Security.ActorContext

  @impl true
  def init(opts) do
    if opts[:decision] in AshAcceptance.Review.decisions(),
      do: {:ok, opts},
      else: {:error, "decision is one of #{Enum.join(AshAcceptance.Review.decisions(), ", ")}"}
  end

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.before_action(changeset, &decide(&1, opts[:decision], context))
  end

  defp decide(changeset, decision, context) do
    item = changeset.data
    tenant = changeset.tenant || item.organization_id
    candidate = Certification.lock_candidate!(item.candidate_id, tenant)
    by = ActorContext.for_actor(context.actor).user_id
    reason = Ash.Changeset.get_argument(changeset, :reason)

    decision = %{
      "item" => item.item_key,
      "item_digest" => argument(changeset, :item_digest, item.item_digest),
      "decision" => decision,
      "by" => by,
      "reason" => reason
    }

    result =
      cond do
        is_nil(candidate) ->
          {:refused, "no such candidate in this tenant"}

        candidate.status == :superseded ->
          {:refused,
           "the decision is stale: a newer candidate of #{candidate.line} superseded this one"}

        true ->
          cert = Certification.certification(candidate)

          AshAcceptance.Review.check_decision(candidate.content, decision,
            qa?: Certification.qa?(context.actor, tenant),
            seen: %{
              "candidate" => argument(changeset, :candidate_digest, candidate.digest),
              "tree" => argument(changeset, :tree_id, candidate.tree_id)
            },
            decided: cert.decisions,
            signatures: cert.signatures
          )
      end

    case result do
      :ok ->
        Ash.Changeset.force_change_attributes(changeset, %{
          decision: decision["decision"],
          decision_reason: reason,
          decided_by_id: by,
          decided_at: DateTime.utc_now()
        })

      refused ->
        Certification.refuse(changeset, refused, :decision)
    end
  end

  defp argument(changeset, name, default),
    do: Ash.Changeset.get_argument(changeset, name) || default
end
