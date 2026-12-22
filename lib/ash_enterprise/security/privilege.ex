defmodule AshEnterprise.Security.Privilege do
  @moduledoc """
  One `(resource, verb)` pair that a role can grant. The catalogue of things that
  can be permitted at all.

  Dataverse names these `prvReadAccount`, `prvWriteAccount`, and so on — one row
  per table per verb. We keep that shape: a privilege is not "read" in the
  abstract, it is "read `AshEnterprise.Accounts.Team`".

  A secured column (`AshEnterprise.Platform.Resource`'s `secured_fields`) gets one more:
  `:read` on `"<Resource>#<field>"`, named `prvRead<Entity>.<field>` (Dataverse keeps
  these in field security profiles; here they are privileges like any other, so a role
  grants them and the union stays the one model). A row grant does not include it.

  ## Seeded, not created

  Privilege rows are **derived from the resource list**, not authored. Every
  platform resource yields up to eight of them, plus one per secured column, and
  `mix ash_enterprise.seed_privileges` regenerates the catalogue after resources
  are added. Hand-creating privileges would let the catalogue drift from what the
  application can actually do — you would be able to grant a privilege on a
  resource that no longer exists, and worse, *not* be able to grant one on a
  resource that does.

  This is also why the resource is organization-owned and not tenant-scoped: the
  catalogue describes the *software*, which is the same for every tenant. Only the
  grants (`RolePrivilege`) are tenant data.

  ## The can_be_* flags

  These mirror `privilege.canbebasic/canbelocal/canbedeep/canbeglobal` and record
  which depths are *legal* for this privilege, which depends on the resource's
  ownership model:

    * A `:user_owned` resource supports all four.
    * A `:business_owned` resource supports `:local`, `:deep`, `:global` — there
      is no owner, so `:basic` is meaningless.
    * An `:organization_owned` resource supports only `:global`. Dataverse says
      this plainly: for organization-owned tables "the only access level choices
      is either the user can do the operation or can't".

  Enforcing this matters because a role granting `:basic` on an
  organization-owned table looks like a restriction and is actually a grant of
  nothing — a silent misconfiguration that an administrator will read as "they
  have access".
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Security,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    cdm_entity: "Privilege",
    changes_authority: [:create],
    extra_extensions: [AshAgent.Effects]

  @behaviour AshPlatform.Security.PrivilegeCatalogue

  alias AshPlatform.Security.PrivilegeCatalogue

  postgres do
    table "privileges"
    repo AshEnterprise.Repo
  end

  attributes do
    uuid_primary_key :id

    attribute :resource_name, :string do
      allow_nil? false
      public? true
      description ~S(The resource module this applies to, e.g. "AshEnterprise.Accounts.Team".)
    end

    attribute :access_right, AshPlatform.Security.Types.AccessRightType do
      allow_nil? false
      public? true
    end

    attribute :name, :string do
      allow_nil? false
      public? true
      description ~S(Human-readable identifier, Dataverse-style: "prvReadTeam".)
    end

    attribute :can_be_basic, :boolean, allow_nil?: false, default: true, public?: true
    attribute :can_be_local, :boolean, allow_nil?: false, default: true, public?: true
    attribute :can_be_deep, :boolean, allow_nil?: false, default: true, public?: true
    attribute :can_be_global, :boolean, allow_nil?: false, default: true, public?: true
  end

  identities do
    identity :unique_privilege, [:resource_name, :access_right]
  end

  actions do
    defaults [:read, :destroy]

    default_accept [
      :resource_name,
      :access_right,
      :name,
      :can_be_basic,
      :can_be_local,
      :can_be_deep,
      :can_be_global
    ]

    create :create do
      primary? true
      upsert? true
      upsert_identity :unique_privilege
      description "Idempotent, because the seeder re-runs on every deploy."
    end

    # The seeder's path: a whole catalogue in bulk, outside the event log
    # (the section registers :seed in ignore_actions). The catalogue is derived
    # from code and diffed at every boot; :create stays the audited,
    # human-facing write.
    seeder do
      upsert_identity :unique_privilege
      upsert_fields [:name, :can_be_basic, :can_be_local, :can_be_deep, :can_be_global]
    end
  end

  # Exposed as an ash_ai tool (`list_privileges`); ADR 0057.
  effects do
    action :read,
      kind: :read,
      read_only?: true,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect
  end

  code_interface do
    define :create
    define :read
  end

  # Resources whose rows belong to no tenant yet carry tenants' content, or
  # whose writes reach across tenants: raw provider landings (every tenant's
  # users' mailboxes, calendars and Slack, sealed but decrypted on read) and
  # erasure scopes (a shred is irreversible), with the person erasures that
  # shred them. A `:global` grant on an untenanted resource is the filter
  # `true`, so a tenant's role holding one reaches every tenant's rows. These are therefore the platform operator's,
  # never a tenant role's: the Administrator auto-grant skips them, and a
  # grant of one can only be made by a system actor
  # (`AshPlatform.Security.Validations.OperatorPrivilegeNeedsSystemActor`,
  # `AshEnterprise.Platform.Seeder.grant_platform_operator/1`).
  #
  # The credential registry's declared operations (ADR 0063) are here for the same reason
  # by another road: the one credential is the deployment's, not a tenant's, and a
  # tenant role's `:global` read would let it call `activate` directly, past the governed
  # act's four-eyes approval. The governed act reaches it through
  # `AshEnterprise.Security.Checks.GovernedCall`, which needs no role.
  #
  # A provider's webhook deliveries (ADR 0063) name no tenant, only the provider's id for
  # what changed, and that can be any tenant's.
  @operator_only [
    "AshEnterprise.Credentialing.RegistryApi",
    "AshEnterprise.Erasure.Key",
    "AshEnterprise.Erasure.PersonErasure",
    "AshEnterprise.Erasure.Scope",
    "AshEnterprise.Ingestion.SourceObject",
    "AshEnterprise.Integration.Operations.Delivery"
  ]

  @doc """
  Whether privileges on `resource_name` (the module's `inspect/1`) are reserved
  for the platform operator: never auto-granted to a tenant's Administrator,
  and grantable only by a system actor.
  """
  @impl AshPlatform.Security.PrivilegeCatalogue
  @spec operator_only?(String.t()) :: boolean()
  def operator_only?(resource_name) when is_binary(resource_name),
    do: PrivilegeCatalogue.base_resource_name(resource_name) in @operator_only

  @doc "The resource names `operator_only?/1` is true for."
  @spec operator_only_resources() :: [String.t()]
  def operator_only_resources, do: @operator_only

  # The builder capability: one privilege that names no resource and grants no
  # rows. It exists so "may build" is a grant like any other — held by the
  # seeded Builder role, checked as a conjunct (`ActorContext.builder?/1`) by the
  # pages and registry doors Builders open. A role called "Builder" that holds
  # no grant is therefore not a builder, and removing the grant removes the
  # capability without a code change.
  #
  # The Administrator auto-grant skips it for the same reason it skips the
  # operator-only resources: "everything a tenant role can be given" must not
  # answer "may build", or the capability would be indistinguishable from
  # being an administrator. Unlike an operator-only privilege, a tenant role may
  # grant it (`RolePrivilege` has no validation refusing it): an administrator
  # assigns the Builder role in the role admin.
  @builder_only ["AshEnterprise.Security.Builder"]

  @doc """
  The privilege name that carries the builder capability. It is a grant key, not
  a resource: the check reads it from the actor's precomputed `ActorContext`.
  """
  @spec builder_capability() :: String.t()
  def builder_capability, do: hd(@builder_only)

  @doc """
  Whether privileges on `resource_name` are the builder capability's: never
  auto-granted to a tenant's Administrator. The grant may be made by any actor
  with write on the role, unlike an `operator_only?/1` privilege.
  """
  @spec builder_only?(String.t()) :: boolean()
  def builder_only?(resource_name) when is_binary(resource_name),
    do: PrivilegeCatalogue.base_resource_name(resource_name) in @builder_only

  @doc "The privilege names `builder_only?/1` is true for."
  @spec builder_only_resources() :: [String.t()]
  def builder_only_resources, do: @builder_only

  # User-owned rows holding one person's own mail, Slack and calendar,
  # projected from the linked accounts they own (ADR 0042, ADR 0024), the
  # business events derived from them (ADR 0051), the joins derived from them
  # (who takes part in a conversation, who attends an event — who-talks-to-whom,
  # as plainly as the rows they join), and their action items, whose
  # commitments are proposed from that mail: readable by that person
  # and nobody else in the tenant. Every privilege on them is grantable at
  # `:basic` only — "I own it" — so no role, an Administrator's included,
  # reaches another user's rows, and hierarchy security does not widen them
  # (`AshPlatform.Security.Checks.HierarchyGrant`). Sharing a row stays the
  # owner's own act (`SharedWithActor`).
  @owner_only [
    # A person's assistant history, which quotes their mail and Slack.
    "AshEnterprise.Assistant.Thread",
    "AshEnterprise.Assistant.Turn",
    # What the person made in it: their pinned apps and their reply drafts.
    "AshEnterprise.Assistant.PinnedApp",
    "AshEnterprise.Assistant.ReplyDraft",
    # The morning brief renders its owner's event titles on read, past the events' own
    # policies, so it is as private as the calendar it summarises.
    "AshEnterprise.Agents.MorningBrief",
    "AshEnterprise.BusinessEvents.Ledger",
    "AshEnterprise.BusinessEvents.Ledger.SimulationEvent",
    # A person's calendar and their action items: a tenant Administrator does not read
    # another member's day.
    "AshEnterprise.Canonical.CalendarEvent",
    "AshEnterprise.Canonical.Conversation",
    "AshEnterprise.Canonical.ConversationParticipant",
    "AshEnterprise.Canonical.EventAttendee",
    "AshEnterprise.Canonical.Message",
    "AshEnterprise.Canonical.Person",
    "AshEnterprise.Canonical.Task",
    # What a person kept of an exploration: a search holds what they typed.
    "AshEnterprise.Explore.SavedSet",
    # Who was nudged about which process task.
    "AshEnterprise.Process.TaskNotice"
  ]

  @doc """
  Whether privileges on `resource_name` (the module's `inspect/1`) are
  owner-only: grantable at `:basic` depth and no wider, whatever the
  resource's ownership model would otherwise allow.
  """
  @impl AshPlatform.Security.PrivilegeCatalogue
  @spec owner_only?(String.t()) :: boolean()
  def owner_only?(resource_name) when is_binary(resource_name),
    do: PrivilegeCatalogue.base_resource_name(resource_name) in @owner_only

  @doc "The resource names `owner_only?/1` is true for."
  @spec owner_only_resources() :: [String.t()]
  def owner_only_resources, do: @owner_only

  # The domains whose rows are who may do what: users, teams, business units and keys
  # (Accounts), roles, grants and sessions (Security). A verb that writes one of
  # them is privileged; reading one is not.
  @authority_domains [AshEnterprise.Accounts, AshEnterprise.Security]

  @doc """
  Whether a privilege makes the role that holds it privileged: what the `security_alerts`
  pack alarms on when the role reaches someone, whatever the role is called.

  A privilege is privileged when one of these holds:

    * its resource is operator-only (`operator_only?/1`), at any verb: reading another
      tenant's landings is the platform operator's alone;
    * its verb reaches an action the resource declares `changes_authority`
      (`AshPlatform.Security.ActionReach`), through `AccessRight.for_action_type/1`:
      write on `UserRole` reaches `set_valid_until`, read on a resource reaches a generic
      action declared there;
    * its verb writes (`create`, `write`, `delete`, `assign` or `share`) a resource of the
      Accounts or Security domain, whose rows are who may do what.

  A secured column's privilege (`"Resource#field"`) is privileged only when its resource is
  operator-only: it grants a read of one column and reaches no action.

  Derived from the resource declarations, never from a role's name. `pairs` is
  `privileged_pairs/0`, passed when many privileges are asked about at once.
  """
  @impl AshPlatform.Security.PrivilegeCatalogue
  @spec privileged?(String.t(), atom(), MapSet.t()) :: boolean()
  def privileged?(resource_name, access_right, pairs \\ privileged_pairs())
      when is_binary(resource_name) and is_atom(access_right) do
    operator_only?(resource_name) or MapSet.member?(pairs, {resource_name, access_right})
  end

  @doc """
  Every `{resource_name, access_right}` pair `privileged?/3` is true for through a
  resource's declarations, from the privilege catalogue's resource list
  (`AshEnterprise.Platform.Seeder.platform_resources/0`). Operator-only resources are
  privileged at every verb on their own and are not listed.

  The declarations are compile-time DSL, so the set is computed once per node and kept in
  `:persistent_term`: a tenant's seeding grants every privilege, and each grant asks.
  """
  @impl AshPlatform.Security.PrivilegeCatalogue
  @spec privileged_pairs() :: MapSet.t({String.t(), atom()})
  def privileged_pairs do
    case :persistent_term.get({__MODULE__, :privileged_pairs}, nil) do
      nil ->
        pairs = compute_privileged_pairs()
        :persistent_term.put({__MODULE__, :privileged_pairs}, pairs)
        pairs

      pairs ->
        pairs
    end
  end

  defp compute_privileged_pairs do
    PrivilegeCatalogue.authority_pairs(
      AshEnterprise.Platform.Seeder.platform_resources(),
      @authority_domains
    )
  end
end
