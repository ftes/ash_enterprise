defmodule AshEnterprise.Test.SilentExtension do
  @moduledoc """
  An extension that declares a door and never answers for it: it defines no `open?/2`, so
  the door is closed to everybody. It is not configured, because a door like this one is
  logged each time it is asked.
  """

  @behaviour AshEnterprise.Surfaces.Extension

  @impl true
  def surfaces, do: []

  @impl true
  def groups, do: []

  @impl true
  def doors, do: [:silent_door]
end
