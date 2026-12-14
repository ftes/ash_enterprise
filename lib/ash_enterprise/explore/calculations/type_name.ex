defmodule AshEnterprise.Explore.Calculations.TypeName do
  @moduledoc """
  What a saved set's type is called, in the reader's language. Empty when the reader may not
  explore that type: a set says no more of it than its address would.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.Labels

  @impl true
  def load(_query, _opts, _context), do: [:type]

  @impl true
  def calculate(sets, _opts, %{actor: actor}) do
    locale = Labels.locale(actor)

    names =
      for key <- sets |> Enum.map(& &1.type) |> Enum.uniq(),
          {:ok, %{resource: resource}} <- [Explore.fetch(key, actor)],
          into: %{},
          do: {key, Labels.type(resource, locale)}

    Enum.map(sets, &names[&1.type])
  end
end
