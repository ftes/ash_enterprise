defmodule AshEnterprise.Quality.Certification.Changes.Sign do
  @moduledoc """
  `CertificationSignature.sign`: before the signature is written, its candidate is locked
  and the signature checked by `AshAcceptance.Certification.check_signature/3`: a QA
  person, not the author of the certifying run, not one who already signed, the candidate
  certifiable (every review item decided, nothing `not_met`, every `insufficient` waived)
  and unchanged since the first signature. The signature keeps the signing digest it
  binds.

  After it is written, the candidate moves on: to `signing` on the first signature, and
  on the last to `signed`, with the statement (`AshAcceptance.Certification.statement/2`)
  written then.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality.Certification
  alias AshEnterprise.Security.ActorContext

  @impl true
  def change(changeset, _opts, context) do
    changeset
    |> Ash.Changeset.before_action(&sign(&1, context))
    |> Ash.Changeset.after_action(&move_on/2)
  end

  defp sign(changeset, context) do
    tenant = changeset.tenant
    by = ActorContext.for_actor(context.actor).user_id
    candidate_id = Ash.Changeset.get_attribute(changeset, :candidate_id)

    case candidate_id && Certification.lock_candidate!(candidate_id, tenant) do
      nil ->
        Ash.Changeset.add_error(changeset,
          field: :candidate_id,
          message: "no such candidate in this tenant"
        )

      %{status: status} when status in [:superseded, :revoked] ->
        Ash.Changeset.add_error(changeset,
          field: :candidate_id,
          message: "the candidate is #{status}: it cannot be signed"
        )

      candidate ->
        cert = Certification.certification(candidate)

        case AshAcceptance.Certification.check_signature(candidate.content, by,
               qa?: Certification.qa?(context.actor, tenant),
               author: candidate.author_id,
               decisions: cert.decisions,
               waivers: cert.waivers,
               signatures: cert.signatures
             ) do
          {:ok, %{"signing_digest" => digest}} ->
            Ash.Changeset.force_change_attributes(changeset, %{
              signer_id: by,
              signing_digest: digest
            })

          refused ->
            Certification.refuse(changeset, refused, :candidate_id)
        end
    end
  end

  defp move_on(_changeset, signature) do
    tenant = signature.organization_id
    candidate = Certification.lock_candidate!(signature.candidate_id, tenant)
    cert = Certification.certification(candidate)
    opts = [actor: SystemActor.oban(), tenant: tenant]

    case AshAcceptance.Certification.status(cert) do
      "signed" ->
        with {:ok, statement} <-
               AshAcceptance.Certification.statement(
                 cert,
                 Certification.statement_opts(candidate)
               ),
             {:ok, _candidate} <-
               candidate
               |> Ash.Changeset.for_update(:mark_signed, %{statement: statement}, opts)
               |> Ash.update() do
          {:ok, signature}
        end

      "signing" when candidate.status == :in_review ->
        with {:ok, _candidate} <- Ash.update(candidate, %{}, [action: :mark_signing] ++ opts) do
          {:ok, signature}
        end

      _state ->
        {:ok, signature}
    end
  end
end
