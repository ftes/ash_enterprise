defmodule Battery.Platform.PrivilegedRoles do
  @moduledoc """
  The battery's privileged-role reads (`ash_platform`), over its own roles and privilege
  catalogue, with the role rows and team memberships its actor context reads.
  """

  use AshPlatform.Security.PrivilegedRoles,
    actor_context: Battery.Platform.ActorContext,
    privilege: Battery.Platform.Privilege,
    role: Battery.Platform.Role
end
