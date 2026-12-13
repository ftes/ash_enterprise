defmodule AshEnterprise.Platform.TenantReferences do
  @moduledoc """
  Every resource's references to other rows, and the check that a person refers only to
  rows of their own tenant.

  Listed in the base's `:extensions` (`AshEnterprise.Platform.Resource`), so every resource
  carries it: it adds `AshEnterprise.Platform.Changes.OwnTenantReferences` to the
  resource's creates and updates. Nothing is declared per resource; `references/1` reads
  what refers to a row from the resource itself:

  | Column | Refers to |
  |---|---|
  | the source of a `belongs_to` | its destination |
  | `owning_business_unit_id`, `owning_user_id`, `owning_team_id` | a business unit, a person, a team. The base's own columns, which are not relationships |
  | `owner_id`, `principal_id` | a person or a team, as `owner_type` or `principal_type` says |
  | `record_id` beside a `resource_name` | a row of the resource it names |
  | `document_version_id`, `source_version_id` | a document in the evidence store, which has a repo of its own and so no foreign key |
  | `organization_id` on a resource the data layer does not scope | the tenant itself |

  Any other id a caller may write, such as an occurrence or a provenance pointer, is not
  covered, and `test/ash_enterprise/security/tenant_references_test.exs` fails on a new one
  until it is either declared as one of these or listed there with the reason.
  """

  use Spark.Dsl.Extension,
    transformers: [AshEnterprise.Platform.TenantReferences.CheckWrites]

  alias Ash.Resource.Info
  alias AshEnterprise.Accounts.{BusinessUnit, Organization, Team, User}

  @typedoc """
  What a column refers to: a resource; a person or team, by the column naming which; or a
  row of the resource a column names.
  """
  @type target :: Ash.Resource.t() | {:principal, atom()} | {:named_by, atom()}

  @owning [
    owning_business_unit_id: BusinessUnit,
    owning_user_id: User,
    owning_team_id: Team
  ]

  @documents [
    document_version_id: AshEvidence.DocumentVersion,
    source_version_id: AshEvidence.DocumentVersion
  ]

  @principals [owner_id: :owner_type, principal_id: :principal_type]

  @doc "The columns of `resource` that refer to another row, and what each refers to."
  @spec references(Ash.Resource.t()) :: %{atom() => target()}
  def references(resource) do
    %{}
    |> add(@owning ++ @documents, resource)
    |> add(principals(resource), resource)
    |> add(named(resource), resource)
    |> add(tenant(resource), resource)
    |> Map.merge(belongs_to(resource))
  end

  defp add(references, columns, resource) do
    for {column, target} <- columns, Info.attribute(resource, column), into: references do
      {column, target}
    end
  end

  defp belongs_to(resource) do
    for %{type: :belongs_to} = relationship <- Info.relationships(resource), into: %{} do
      {relationship.source_attribute, relationship.destination}
    end
  end

  defp principals(resource) do
    for {column, type} <- @principals,
        match?(%{type: AshPlatform.Types.OwnerType}, Info.attribute(resource, type)),
        do: {column, {:principal, type}}
  end

  defp named(resource) do
    if Info.attribute(resource, :resource_name),
      do: [record_id: {:named_by, :resource_name}],
      else: []
  end

  defp tenant(resource) do
    if Info.multitenancy_strategy(resource), do: [], else: [organization_id: Organization]
  end
end
