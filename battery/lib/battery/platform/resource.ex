defmodule Battery.Platform.Resource do
  @moduledoc """
  The battery's platform base (`ash_platform`, ADR 0087), declared the way a host
  declares its own: audit into the battery's AshEvents log, and the `ash_bpmn` engine's
  narrowed bypass.
  """

  use AshPlatform.Resource,
    event_log: Battery.Events.EventLog,
    engines: [AshBpmn.Checks.AshBpmnInteraction]
end
