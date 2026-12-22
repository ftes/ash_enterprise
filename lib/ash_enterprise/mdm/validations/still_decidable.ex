defmodule AshEnterprise.Mdm.Validations.StillDecidable do
  @moduledoc """
  On `MatchCandidate.confirm` and `:reject`: what the verdict acts on is still
  there. The staged row it promotes or rejects exists, and the golden it would
  merge into was not erased.

  A person erase supersedes every pending candidate naming the erased person or
  a staged row it deleted (`AshEnterprise.Erasure.Changes.ErasePerson`), so a
  candidate like that is no longer pending. One left pending by an erase that
  ran before the erase did so would otherwise raise from inside the verdict
  (the staged row's `Ash.get!`, or the refold that refuses an erased person).
  It is refused here instead, as not found: there is nothing left to decide.

  Both are read with authorization off, as the verdict itself reads them, and
  only to answer "still there?" and "erased?". Who may decide at all is
  `GoldenReadable`'s and the policies' to say. It runs only when the checks
  before it passed (`only_when_valid?`), so a person refused the golden learns
  nothing from it, and it adds no access.
  """

  use Ash.Resource.Validation

  require Ash.Query

  alias AshEnterprise.Erasure.PersonErasure
  alias AshEnterprise.Mdm.StagedRecord

  @impl true
  def validate(changeset, _opts, _context) do
    candidate = changeset.data
    tenant = changeset.tenant

    cond do
      staged_gone?(candidate.staged_record_id, tenant) ->
        {:error, not_found(StagedRecord, candidate.staged_record_id)}

      golden_erased?(candidate.golden_id, tenant) ->
        {:error, not_found(AshEnterprise.Canonical.Person, candidate.golden_id)}

      true ->
        :ok
    end
  end

  defp staged_gone?(nil, _tenant), do: false

  defp staged_gone?(id, tenant) do
    not (StagedRecord
         |> Ash.Query.filter(id == ^id)
         |> Ash.exists?(tenant: tenant, authorize?: false))
  end

  defp golden_erased?(nil, _tenant), do: false

  defp golden_erased?(id, tenant) do
    case Ash.get(AshEnterprise.Canonical.Person, id, tenant: tenant, authorize?: false) do
      {:ok, person} -> PersonErasure.erased_person?(person, tenant)
      {:error, _gone} -> true
    end
  end

  defp not_found(resource, id),
    do: Ash.Error.Query.NotFound.exception(resource: resource, primary_key: %{id: id})
end
