defmodule AshEnterprise.Quality.Certification.Changes.Waive do
  @moduledoc """
  `CertificationWaiver.waive`: before the waiver is written, its candidate is locked and
  the waiver checked by `AshAcceptance.Certification.check_waiver/3`: a QA person, an
  `insufficient` criterion (never `not_met`), a written reason, signing not started, and
  the criterion not waived yet. The person waiving is the actor.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Quality.Certification
  alias AshEnterprise.Security.ActorContext

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, &waive(&1, context))
  end

  defp waive(changeset, context) do
    tenant = changeset.tenant
    by = ActorContext.for_actor(context.actor).user_id
    candidate_id = Ash.Changeset.get_attribute(changeset, :candidate_id)

    case candidate_id && Certification.lock_candidate!(candidate_id, tenant) do
      nil ->
        Ash.Changeset.add_error(changeset,
          field: :candidate_id,
          message: "no such candidate in this tenant"
        )

      candidate ->
        cert = Certification.certification(candidate)

        waiver = %{
          "criterion" => Ash.Changeset.get_attribute(changeset, :criterion),
          "reason" => Ash.Changeset.get_attribute(changeset, :reason),
          "by" => by
        }

        result =
          AshAcceptance.Certification.check_waiver(candidate.content, waiver,
            qa?: Certification.qa?(context.actor, tenant),
            decisions: cert.decisions,
            waivers: cert.waivers,
            signatures: cert.signatures
          )

        changeset
        |> Ash.Changeset.force_change_attribute(:waived_by_id, by)
        |> Certification.refuse(result, :criterion)
    end
  end
end
