defmodule AshEnterprise.Forecast.ForecastRun.Changes.RequireResultOrAbstention do
  @moduledoc """
  A run stores a result or a typed abstention — exactly one (ADR 0098
  Decision 1). A run with neither would be an unreadable hole; a run with
  both would let two answers coexist on one row.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    has_result = not is_nil(Ash.Changeset.get_attribute(changeset, :result))
    has_abstention = not is_nil(Ash.Changeset.get_attribute(changeset, :abstention))

    case {has_result, has_abstention} do
      {true, false} ->
        changeset

      {false, true} ->
        changeset

      _ ->
        Ash.Changeset.add_error(changeset,
          field: :result,
          message: "a run stores a result or a typed abstention, exactly one"
        )
    end
  end
end
