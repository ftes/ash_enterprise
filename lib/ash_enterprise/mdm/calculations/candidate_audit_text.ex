defmodule AshEnterprise.Mdm.Calculations.CandidateAuditText do
  @moduledoc """
  Tells the steward that a pair was drawn at random for a check
  (`AshEnterprise.Mdm.Audit`), without saying what the band table made of it.
  Nil on every other pair.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  @impl true
  def load(_query, _opts, _context), do: [:audit_of]

  @impl true
  def calculate(records, _opts, _context), do: {:ok, Enum.map(records, &text/1)}

  defp text(%{audit_of: nil}), do: nil

  defp text(_candidate) do
    dgettext(
      "match_rules",
      "Picked at random to check the matcher. Decide it as you would any pair: the score is hidden so that it does not sway you."
    )
  end
end
