defmodule AshEnterprise.Provenance.Tenancy do
  @moduledoc """
  Whether a record the reader's own read returned is one of the reader's tenant
  (ADR 0078, the 2026-12-12 amendment).

  The read already decides it for a resource scoped to a tenant. A few registered
  resources are in none, and `AshEnterprise.Provenance.Registry.tenancy/1` says for each
  why an address for it is safe. A judged fact is the one that has to be looked into:
  the facts table carries no organization, so a grant on it reaches every tenant's
  facts. What admitted a fact is in a tenant, and an asked fact names its organization in
  its scope. A fact is found only when one of the two is the reader's tenant. One that
  has neither cannot be shown to be theirs, and is not found.

  Asking whether the admission is in the reader's tenant is the one thing read here with
  authorization off, and it can only refuse: whether the reader may read the admission is
  the explainer's question, and its answer is an `:unreadable` gap.
  """

  require Ash.Query

  alias AshEnterprise.Documents.PaperAnswer
  alias AshEnterprise.SystemOne.{Banding, Fact, HumanVerdict}

  @doc "Whether `record` may be found by a reader in `tenant`."
  @spec ours?(AshEnterprise.Provenance.Registry.tenancy(), Ash.Resource.record(), term()) ::
          boolean()
  def ours?(tenancy, _record, _tenant) when tenancy in [:tenant, :shared, :operator], do: true
  def ours?(:proved, %Fact{} = fact, tenant), do: scoped?(fact, tenant) or admitted?(fact, tenant)
  def ours?(_unknown, _record, _tenant), do: false

  defp scoped?(%{scope: %{"organization" => organization}}, tenant),
    do: not is_nil(tenant) and organization == tenant

  defp scoped?(_fact, _tenant), do: false

  defp admitted?(%{admission_id: nil}, _tenant), do: false
  defp admitted?(_fact, nil), do: false

  # A person's fact was admitted by a verdict or by an answer on a paper.
  defp admitted?(%{admission_grade: :person, admission_id: id}, tenant),
    do: Enum.any?([HumanVerdict, PaperAnswer], &here?(&1, id, tenant))

  defp admitted?(%{admission_id: id}, tenant), do: here?(Banding, id, tenant)

  defp here?(resource, id, tenant) do
    resource
    |> Ash.Query.filter(id == ^id)
    |> Ash.exists?(tenant: tenant, authorize?: false)
  end
end
