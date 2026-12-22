defmodule AshEnterprise.Mdm.Calculations.AuditFindingsText do
  @moduledoc """
  What the random check of the band table found for pairs a rule set scored
  (`AshEnterprise.Mdm.Audit.findings/2`), in sentences: of the pairs it would
  have merged, how many were two different records; of those it would have kept
  apart, how many were one record; each with the range the true share likely
  falls in, so a reader does not take three checks for a rate.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Mdm.Audit

  @impl true
  def load(_query, _opts, _context), do: [:content_hash]

  @impl true
  def calculate(records, _opts, context) do
    {:ok, Enum.map(records, &text(Audit.findings(&1.content_hash, context.tenant)))}
  end

  defp text(%{admit: admit, omit: omit}) do
    case [line(:admit, admit), line(:omit, omit)] |> Enum.reject(&is_nil/1) do
      [] -> dgettext("match_rules", "No pair these rules scored has been checked at random yet.")
      lines -> Enum.join(lines, "\n")
    end
  end

  defp line(_band, %{decided: 0, waiting: 0}), do: nil

  defp line(:admit, %{decided: 0, waiting: waiting}),
    do:
      dgettext(
        "match_rules",
        "Pairs that would have merged on their own, waiting for a check: %{waiting}.",
        waiting: waiting
      )

  defp line(:omit, %{decided: 0, waiting: waiting}),
    do:
      dgettext(
        "match_rules",
        "Pairs that would have been kept apart, waiting for a check: %{waiting}.",
        waiting: waiting
      )

  defp line(band, finding) do
    bindings = [
      decided: finding.decided,
      wrong: finding.wrong,
      low: percent(finding.low),
      high: percent(finding.high)
    ]

    found =
      case band do
        :admit ->
          dgettext(
            "match_rules",
            "Pairs that would have merged on their own, checked by a steward: %{decided}. Found to be two different records: %{wrong} (likely %{low} to %{high} of all such pairs).",
            bindings
          )

        :omit ->
          dgettext(
            "match_rules",
            "Pairs that would have been kept apart, checked by a steward: %{decided}. Found to be the same record: %{wrong} (likely %{low} to %{high} of all such pairs).",
            bindings
          )
      end

    if finding.waiting > 0,
      do:
        found <>
          " " <>
          dgettext("match_rules", "Still waiting for a check: %{waiting}.",
            waiting: finding.waiting
          ),
      else: found
  end

  defp percent(share) do
    rounded = Float.round(share * 100, 1)
    shown = if rounded == Float.round(rounded), do: trunc(rounded), else: rounded
    "#{shown}%"
  end
end
