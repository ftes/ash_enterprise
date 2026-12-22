defmodule AshEnterprise.Explore.Preparations.ReadableTypes do
  @moduledoc """
  Supplies `AshEnterprise.Explore.Type`'s rows: the types the read's actor may explore,
  named in their language (`AshEnterprise.Explore.Labels.locale/1`).
  """

  use Ash.Resource.Preparation

  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Labels, Type}

  @impl true
  def prepare(query, _opts, %{actor: actor}) do
    locale = Labels.locale(actor)

    Ash.DataLayer.Simple.set_data(
      query,
      for type <- Explore.types(actor) do
        struct!(Type,
          id: type.key,
          name: Labels.type(type.resource, locale),
          area: Labels.area(type.domain, locale),
          href: Explore.Page.path(type)
        )
      end
    )
  end
end
