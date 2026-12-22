defmodule AshEnterprise.Quality.Certification.Changes.RecordStatement do
  @moduledoc """
  `CertificationCandidate.mark_signed`: keeps the statement the last signature wrote, its
  digest (`AshAcceptance.Certification.statement_digest/1`), when it was signed and when
  it stops letting a deploy through (`AshEnterprise.Quality.Certification.ttl_days/0`).
  """

  use Ash.Resource.Change

  alias AshEnterprise.Quality.Certification

  @impl true
  def change(changeset, _opts, _context) do
    statement = Ash.Changeset.get_argument(changeset, :statement)
    now = DateTime.utc_now()

    Ash.Changeset.force_change_attributes(changeset, %{
      statement: statement,
      statement_digest: AshAcceptance.Certification.statement_digest(statement),
      signed_at: now,
      expires_at: DateTime.add(now, Certification.ttl_days(), :day)
    })
  end
end
