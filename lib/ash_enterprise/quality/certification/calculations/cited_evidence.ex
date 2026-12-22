defmodule AshEnterprise.Quality.Certification.Calculations.CitedEvidence do
  @moduledoc """
  The atoms a review item's model answer cited, as labeled pairs
  (`%{"term", "value", "key", "review"}`, `AshA2ui` `pairs`): the atom's id and kind as
  the term, its text as the value, and, for a figure, a review citation linking to it.
  Atoms the model only shortlisted are left out; the item's `cited_atoms` keeps them.
  """

  use Ash.Resource.Calculation

  @impl true
  def load(_query, _opts, _context), do: [:id, :cited_atoms, :decision]

  @impl true
  def calculate(records, _opts, _context), do: Enum.map(records, &pairs/1)

  defp pairs(item) do
    for atom <- item.cited_atoms || [], atom["cited"] != false, do: pair(item, atom)
  end

  defp pair(item, atom) do
    %{
      "term" => "#{atom["id"]} (#{atom["kind"]})",
      "value" => atom["text"] || atom["digest"],
      "key" => atom["id"],
      "action" => false,
      "review" => review(item, atom)
    }
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp review(_item, %{"figure_sha256" => nil}), do: nil
  defp review(_item, atom) when not is_map_key(atom, "figure_sha256"), do: nil

  defp review(item, atom) do
    %{
      "state" => if(item.decision, do: "reviewed", else: "pending"),
      "href" => "/app/certification/figures/#{item.id}/#{atom["figure_sha256"]}"
    }
  end
end
