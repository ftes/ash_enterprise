defmodule AshEnterprise.Explore.Actions.ForgetSet do
  @moduledoc """
  `SavedSet.forget`: removes one of the person's own saved sets, found through `:mine` as
  them, so nobody else's is ever reached, a shared one included (ADR 0052).
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias AshEnterprise.Explore.SavedSet

  @impl true
  def run(%{arguments: %{set_id: id}}, _opts, context) do
    opts = context |> Ash.Context.to_opts() |> Keyword.take([:actor, :tenant, :tracer])

    SavedSet
    |> Ash.Query.for_read(:mine, %{}, opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one(authorize?: true)
    |> case do
      {:ok, %SavedSet{} = set} ->
        set
        |> Ash.Changeset.for_destroy(:remove, %{}, opts)
        |> Ash.destroy(authorize?: false)

      {:ok, nil} ->
        {:error, Ash.Error.Query.NotFound.exception(resource: SavedSet, primary_key: id)}

      {:error, error} ->
        {:error, error}
    end
  end
end
