defmodule AshEnterprise.Accounts.Changes.StampUnplaced do
  @moduledoc """
  Records on a person when they were taken out of their business unit, and forgets it when
  they are placed again (`AshEnterprise.Accounts.User`, `unplaced_on`).

  A person who registered and was never placed has waited since they registered, which the
  row already says. One taken out of a unit has waited since then, and nothing on the row
  said so.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    unit = Ash.Changeset.get_attribute(changeset, :owning_business_unit_id)

    cond do
      unit != nil ->
        Ash.Changeset.force_change_attribute(changeset, :unplaced_on, nil)

      changeset.data.owning_business_unit_id != nil ->
        Ash.Changeset.force_change_attribute(changeset, :unplaced_on, DateTime.utc_now())

      true ->
        changeset
    end
  end
end
