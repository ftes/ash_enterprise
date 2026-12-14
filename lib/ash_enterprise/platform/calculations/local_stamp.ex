defmodule AshEnterprise.Platform.Calculations.LocalStamp do
  @moduledoc """
  A timestamp attribute written on the operator's wall clock
  (`AshEnterprise.Platform.LocalTime`): `Mon 12 Oct 09:30`, or `never` when
  nil. `field:` names the attribute; `relative?: true` appends `· 12 min ago`.
  In the language the reader's page is in (`AshEnterprise.Explore.Labels.locale/1`).
  Display-only — sort and filter on the attribute itself.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Platform.LocalTime

  @impl true
  def init(opts) do
    if is_atom(opts[:field]) and not is_nil(opts[:field]),
      do: {:ok, opts},
      else: {:error, "field is required"}
  end

  @impl true
  def load(_query, opts, _context), do: [opts[:field]]

  @impl true
  def calculate(records, opts, context) do
    locale = Labels.locale(context.actor)
    {:ok, Enum.map(records, &stamp(Map.get(&1, opts[:field]), opts[:relative?], locale))}
  end

  defp stamp(%Date{} = date, _relative?, locale), do: LocalTime.day(date, locale)
  defp stamp(nil, _relative?, locale), do: LocalTime.stamp(nil, locale)

  defp stamp(at, true, locale),
    do: "#{LocalTime.stamp(at, locale)} · #{LocalTime.ago(at, locale)}"

  defp stamp(at, _relative?, locale), do: LocalTime.stamp(at, locale)
end
