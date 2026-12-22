defmodule Battery.Platform.ActorContext do
  @moduledoc """
  The battery's actor context (`ash_platform`), over its own business units, team
  memberships, role rows, role privileges and access grants.
  """

  use AshPlatform.Security.ActorContext,
    business_unit: Battery.Platform.BusinessUnit,
    team_membership: Battery.Platform.TeamMembership,
    user_role: Battery.Platform.UserRole,
    team_role: Battery.Platform.TeamRole,
    role_privilege: Battery.Platform.RolePrivilege,
    access_grant: Battery.Platform.AccessGrant
end
