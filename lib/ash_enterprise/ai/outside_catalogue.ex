defmodule AshEnterprise.AI.OutsideCatalogue do
  @moduledoc """
  A model's intent named a surface outside the catalogue its call was given,
  or chose `:show_surface` without naming one
  (`AshEnterprise.AI.RequestClassifier.cast_intent/3`).

  The intent is refused, not repaired: the request reads as not understood,
  and no surface is chosen on the model's behalf (ADR 0046 items 3 and 4).
  """

  use Splode.Error, fields: [:surface, :catalogue], class: :invalid

  @impl true
  def message(%{surface: nil, catalogue: catalogue}) do
    "The model chose to show a surface but named none. " <> available(catalogue)
  end

  def message(%{surface: surface, catalogue: catalogue}) do
    "The model named the surface #{inspect(surface)}, which is not in this request's " <>
      "catalogue. " <> available(catalogue)
  end

  defp available([]), do: "No surface was available for this request."
  defp available(catalogue), do: "Available: #{Enum.join(catalogue, ", ")}."
end
