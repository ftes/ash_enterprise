defmodule AshEnterprise.Worlds.Changes.KeepToWorld do
  @moduledoc """
  Refuses a write that carries a world (`context.world`, which `AshEnterprise.Worlds` puts
  under `shared:`) and is not one of it: a write to a resource with no rows of a world, or one
  whose execution context is missing, unreadable or live (ADR 0080, decision 5: a context
  that cannot be read refuses, and is never assumed live).

  The page's own refusal is the closed list `AshEnterprise.Worlds.actions/0`. This one is for
  what an action on that list calls with its own context: a change added to it later that
  writes a live record fails here instead of writing it. A write that carries no world is not
  looked at, so this is no proof about a call that drops the context.

  Applied by `AshEnterprise.Platform.Resource` to every audited resource. It reads the
  changeset only.
  """

  use Ash.Resource.Change

  @impl true
  def change(%{context: %{world: ref}} = changeset, _opts, _context) when not is_nil(ref) do
    cond do
      not List.keymember?(AshEnterprise.Worlds.resources(), changeset.resource, 0) ->
        refuse(changeset, "is not part of the scenario this was asked for in")

      not scenario?(changeset.context) ->
        refuse(changeset, "does not say which execution context it runs in")

      true ->
        changeset
    end
  end

  def change(changeset, _opts, _context), do: changeset

  defp scenario?(context),
    do: AshBpmn.ExecutionContext.from_context(context) == {:ok, :scenario}

  defp refuse(changeset, problem),
    do: Ash.Changeset.add_error(changeset, "the record #{problem}; nothing was written")

  # Reads no clock and no row.
  @impl true
  def temporal_safe?(_opts), do: true
end
