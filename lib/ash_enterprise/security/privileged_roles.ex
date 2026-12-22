defmodule AshEnterprise.Security.PrivilegedRoles do
  @moduledoc """
  Which roles are privileged, by what they grant, and who holds a role: the reads behind
  the `security_alerts` pack's stamps (`AshEnterprise.Security.Changes.StampRoleName`,
  `StampTeamGrant`, `AshPlatform.Security.Changes.StampPrivilegeGrant`) and its review's
  `role_holders` exclusion.

  `AshPlatform.Security.PrivilegedRoles` over this application's roles and privilege
  catalogue (`AshEnterprise.Security.Privilege`), with the role rows and team memberships
  its actor context reads: who holds a role here is what
  `AshEnterprise.Security.ActorContext` counts. The rules, and why these never run from a
  policy check, are documented there.
  """

  use AshPlatform.Security.PrivilegedRoles,
    actor_context: AshEnterprise.Security.ActorContext,
    privilege: AshEnterprise.Security.Privilege,
    role: AshEnterprise.Security.Role
end
