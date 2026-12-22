defmodule AshEnterprise.Journeys.Processes do
  @moduledoc """
  The processes a journey can expect a task of (`AshJourneys.ProcessRegistry`): every
  process the recipe packs ship (`AshEnterprise.Bpmn.Packs`), by its key. A pack
  installs its processes as drafts for a person to publish, so these are the
  processes a tenant can run, and a journey's world publishes the ones it needs.

  A key no pack ships has no process, and a pack that does not load has none either,
  so a journey naming one of its processes fails verification.
  """

  @behaviour AshJourneys.ProcessRegistry

  alias AshEnterprise.Bpmn.Packs

  @impl true
  def process(key) when is_binary(key) do
    Enum.find_value(Packs.names(), fn name ->
      with {:ok, pack} <- Packs.load(name),
           %{xml: xml} <- Enum.find(pack.processes, &(&1.key == key)) do
        xml
      else
        _none -> nil
      end
    end)
  end
end
