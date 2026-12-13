defmodule AshEnterprise.Accounts do
  @moduledoc """
  Identity and organizational structure: users, the business-unit tree, teams,
  positions and the tenant itself.

  This is the domain the security model reads from. `BusinessUnit` carries the
  materialized path that grant depth expands over, and `Team` is the non-user
  half of polymorphic ownership -- so a change here is a change to what
  `AshEnterprise.Security.ActorContext` can resolve.
  """
  use Ash.Domain,
    otp_app: :ash_enterprise,
    extensions: [
      AshAdmin.Domain,
      AshJsonApi.Domain,
      AshGraphql.Domain,
      AshAi,
      AshAgent.Effects.Domain
    ]

  # Exposure is opt-in per resource: a resource only appears in an API once it
  # declares a type here AND in its own `json_api` / `graphql` block. A new
  # internal resource is therefore never accidentally public.
  #
  # Note what is NOT exposed: Token (authentication plumbing) and the whole
  # Security domain (a filterable public API over the authorization tables is a
  # map of the security model). Both are reachable through the admin UI and MCP
  # tools, which run through the same policies.
  #
  # Lists are served by each resource's `:list`, whose paging is required: an index or
  # list request that names no page gets 50 rows and a cursor, never the whole table
  # (test/ash_enterprise/platform/bounded_reads_test.exs). `:read` stays the primary,
  # unpaged read for internal callers and single-record gets.
  graphql do
    queries do
      get AshEnterprise.Accounts.Organization, :get_organization, :read
      list AshEnterprise.Accounts.BusinessUnit, :list_business_units, :list
      list AshEnterprise.Accounts.Team, :list_teams, :list
      list AshEnterprise.Accounts.Position, :list_positions, :list
    end
  end

  json_api do
    routes do
      base_route "/business_units", AshEnterprise.Accounts.BusinessUnit do
        get :read
        index :list
        post :create
      end

      base_route "/teams", AshEnterprise.Accounts.Team do
        get :read
        index :list
        post :create
      end

      base_route "/positions", AshEnterprise.Accounts.Position do
        get :read
        index :list
      end
    end
  end

  admin do
    show? true
  end

  # Read-only tools. An agent needs to resolve "user XYZ" to an id before it can
  # act on them, and these are how it does that -- through the same policies, so
  # it can only find users the requesting human could find.
  #
  # Reads are safe to expose broadly because Ash *filters* rather than forbids:
  # a lookup returns the subset the actor may see, never a leak and never a 403
  # that confirms a record exists.
  tools do
    tool :list_users, AshEnterprise.Accounts.User, :read do
      description "Find users. Use this to resolve a name or email to a user id."
    end

    tool :list_business_units, AshEnterprise.Accounts.BusinessUnit, :read do
      description "List business units, the hierarchy that scopes role assignments."
    end

    tool :list_teams, AshEnterprise.Accounts.Team, :read do
      description "List teams. Owner teams can hold roles; access teams cannot."
    end
  end

  resources do
    resource AshEnterprise.Accounts.Token
    resource AshEnterprise.Accounts.ApiKey
    resource AshEnterprise.Accounts.SignInLockout
    resource AshEnterprise.Accounts.UserIdentity

    resource AshEnterprise.Accounts.User do
      define :get_user_by_email, action: :get_by_email, args: [:email]
      define :get_active_user_by_email, action: :get_active_by_email, args: [:email]
      define :get_user, action: :read, get_by: [:id]
    end

    # The organizational structure. Order here is documentation, not dependency:
    # Organization is the tenant, BusinessUnit is the access hierarchy inside it,
    # and Teams are the principals that hang off business units.
    resource AshEnterprise.Accounts.Organization do
      define :get_organization, action: :read, get_by: [:id]
      define :list_organizations, action: :read
    end

    resource AshEnterprise.Accounts.BusinessUnit
    resource AshEnterprise.Accounts.PlacementUnit

    resource AshEnterprise.Accounts.Team do
      # Undo a delete within the restore window (q10): find it among the archived, then
      # restore it. Human-only.
      define :get_archived_team, action: :archived, get_by: [:id]
      define :restore_team, action: :restore
    end

    resource AshEnterprise.Accounts.TeamMembership
    resource AshEnterprise.Accounts.Offboarding

    # The job hierarchy, as distinct from the organizational one. Drives
    # hierarchy security in :position mode, which reaches across business units.
    resource AshEnterprise.Accounts.Position

    # The legacy estate, projected into a table this application owns. Sits in Accounts rather
    # than Legacy on purpose: the point of a projection is that the result is an ordinary
    # resource of this application's, and filing it next to the legacy read model would suggest
    # otherwise. See its moduledoc for why it is not `User` yet.
    resource AshEnterprise.Accounts.ProjectedUser
  end
end
