defmodule AshEnterprise.Quality.Certification.Calculations.FigureReview do
  @moduledoc """
  A review item's figure as an `AshA2ui.Review` citation: `href` is the address
  `AshEnterpriseWeb.CertificationFigureController` serves it at, and the state is
  `"reviewed"` once a person decided the item, `"pending"` before. An item with no
  figure has no review.
  """

  use Ash.Resource.Calculation

  @impl true
  def load(_query, _opts, _context), do: [:id, :figure_sha256, :decision, :claim]

  @impl true
  def calculate(records, _opts, _context) do
    Enum.map(records, fn
      %{figure_sha256: nil} ->
        nil

      item ->
        %{
          "state" => if(item.decision, do: "reviewed", else: "pending"),
          "href" => "/app/certification/figures/#{item.id}/#{item.figure_sha256}"
        }
    end)
  end
end
