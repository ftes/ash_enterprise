defmodule AshEnterprise.Accounts.Preparations.PlacementUnits do
  @moduledoc """
  The rows of `AshEnterprise.Accounts.PlacementUnit`: the business units of every active
  organization that are active and not disabled, each named from its organization down.

  Runs once the read is authorized, and reads the units without authorization: who may ask is
  the resource's policy. The root unit is left out of a name where it repeats the
  organization's.
  """

  use Ash.Resource.Preparation

  require Ash.Query

  alias AshEnterprise.Accounts.{BusinessUnit, Organization, PlacementUnit}

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, &Ash.DataLayer.Simple.set_data(&1, rows()))
  end

  defp rows do
    organizations =
      Organization
      |> Ash.Query.filter(lifecycle_status == :active)
      |> Ash.Query.select([:id, :name])
      |> Ash.read!(authorize?: false)
      |> Map.new(&{&1.id, &1.name})

    units =
      BusinessUnit
      |> Ash.Query.select([
        :id,
        :name,
        :path,
        :organization_id,
        :is_disabled,
        :lifecycle_status
      ])
      |> Ash.read!(authorize?: false, tenant: nil)

    names = Map.new(units, &{&1.id, &1.name})

    for %{is_disabled: false, lifecycle_status: :active} = unit <- units,
        organization = organizations[unit.organization_id] do
      struct!(PlacementUnit, id: unit.id, label: label(organization, unit, names))
    end
  end

  defp label(organization, unit, names) do
    chain = unit.path |> String.split("/", trim: true) |> Enum.map(&Map.get(names, &1, "?"))

    chain =
      case chain do
        [^organization | rest] -> rest
        chain -> chain
      end

    Enum.join([organization | chain], " / ")
  end
end
