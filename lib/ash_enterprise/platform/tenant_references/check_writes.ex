defmodule AshEnterprise.Platform.TenantReferences.CheckWrites do
  @moduledoc """
  Adds `AshEnterprise.Platform.Changes.OwnTenantReferences` to a resource's creates and
  updates. See `AshEnterprise.Platform.TenantReferences`.
  """

  use Spark.Dsl.Transformer

  @impl true
  def transform(dsl) do
    Ash.Resource.Builder.add_change(
      dsl,
      {AshEnterprise.Platform.Changes.OwnTenantReferences, []},
      on: [:create, :update]
    )
  end
end
