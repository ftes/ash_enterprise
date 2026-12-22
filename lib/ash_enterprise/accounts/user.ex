defmodule AshEnterprise.Accounts.User do
  @moduledoc """
  A person who can sign in, and the actor every policy is evaluated against.

  Business-owned rather than user-owned, which has a consequence worth knowing
  before writing a policy over users -- see the comment below.
  """
  # Dataverse's `systemuser` is BusinessOwned: a user belongs to a business unit
  # rather than being owned by a principal. So Local/Deep depth checks work on
  # users, but Basic does not -- there is no owner to compare an actor against.
  #
  # Tenancy and soft delete are off for now:
  #   - tenant?: Organization does not exist yet (Phase 5). Turning it on before
  #     then would make organization_id required with nothing to point at, and
  #     would break registration.
  #   - archival?: sign-in looks users up by email. A soft-deleted user must not
  #     silently remain authenticable, and Dataverse models this as
  #     `isdisabled`/`state_code` rather than deletion. Deactivation, not archival.
  use AshEnterprise.Platform.Resource,
    otp_app: :ash_enterprise,
    domain: AshEnterprise.Accounts,
    ownership: :business_owned,
    tenant?: false,
    archival?: false,
    cdm_entity: "SystemUser",
    # Each moves what a user's grants, or a manager's, reach.
    changes_authority: [:assign_manager, :assign_position, :assign_to_business_unit],
    # The holder of a task reads whom it may be handed to (the task board's
    # Delegate picker), with no grant on users: see `delegate_candidates`. The
    # platform operator reaches the people in no business unit, and nobody else does.
    extra_grants: [
      {AshEnterprise.Security.Checks.TaskDelegates, reads: [:delegate_candidates]},
      AshEnterprise.Security.Checks.UnplacedPeople
    ],
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshAuthentication, AshAgent.Effects]

  # Sign-in through the deployment's OpenID Connect identity provider (ADR 0071) is
  # declared only when the deployment configures one, so an unconfigured deployment
  # shows no provider button that cannot work. `config/config.exs` sets it from
  # `OIDC_BASE_URL` at compile time; the endpoints and secrets themselves are read at
  # runtime (`AshEnterprise.Secrets`). Turning it on or off needs a recompile, as
  # with `Accounts.TokenPolicy`.
  @oidc_sign_in? Application.compile_env(:ash_enterprise, :oidc_sign_in?, false)

  authentication do
    add_ons do
      log_out_everywhere do
        apply_on_password_change? true
      end

      confirmation :confirm_new_user do
        monitor_fields [:email]
        confirm_on_create? true
        confirm_on_update? false
        require_interaction? true
        confirmed_at_field :confirmed_at
        # `:provision_with_password` is the seeder's: confirmed on creation, no
        # email sent, system actors only (`Validations.ProvisionedBySystemActor`).
        auto_confirm_actions [
          :reset_password_with_token,
          :provision_with_password
        ]

        sender AshEnterprise.Accounts.User.Senders.SendNewUserConfirmationEmail
      end
    end

    tokens do
      enabled? true
      token_resource AshEnterprise.Accounts.Token
      signing_secret AshEnterprise.Secrets
      token_lifetime AshEnterprise.Accounts.TokenPolicy.lifetime()
      store_all_tokens? true
      require_token_presence_for_authentication? true
    end

    strategies do
      password :password do
        identity_field :email
        hash_provider AshAuthentication.BcryptProvider

        resettable do
          sender AshEnterprise.Accounts.User.Senders.SendPasswordResetEmail
          # these configurations will be the default in a future release
          password_reset_action_name :reset_password_with_token
          request_password_reset_action_name :request_password_reset_token
        end
      end

      remember_me :remember_me

      api_key :api_key do
        api_key_relationship :valid_api_keys
      end

      # One identity provider for the deployment. No registration: the first sign-in
      # links only to an existing, confirmed, active user whose email the provider
      # asserts as verified, and anything else is refused (`:sign_in_with_oidc`).
      if @oidc_sign_in? do
        oidc :oidc do
          base_url AshEnterprise.Secrets
          client_id AshEnterprise.Secrets
          client_secret AshEnterprise.Secrets
          redirect_uri AshEnterprise.Secrets
          registration_enabled? false
          identity_resource AshEnterprise.Accounts.UserIdentity
          trust_email_verified? true
          email_field :email
          nonce true
          code_verifier true
          authorization_params scope: "openid email profile"
        end
      end
    end
  end

  postgres do
    table "users"
    repo AshEnterprise.Repo
  end

  actions do
    defaults [:read]

    update :assign_manager do
      description """
      Sets the user's manager. Security-relevant when hierarchy security runs in
      `:manager` mode: it changes what the manager can reach without touching any
      role.
      """

      accept [:manager_id]
      require_atomic? false
      validate AshEnterprise.Accounts.Validations.NoManagerCycle
    end

    update :assign_position do
      description """
      Places the user in the job hierarchy. Security-relevant when hierarchy
      security runs in `:position` mode.
      """

      accept [:position_id]
      require_atomic? false
    end

    update :assign_to_business_unit do
      description """
      Places a user in the organizational hierarchy.

      This is a security-relevant operation, not an administrative detail: a
      user's business unit is what `:local` and `:deep` grants are evaluated
      against, so moving someone between units silently changes what every role
      they hold can reach.

      Deliberately a named action rather than a generic `:update`. It shows up in
      the audit log as `assign_to_business_unit` rather than as an anonymous
      update, which is the difference between an auditable reorganization and a
      row that changed for unknown reasons.

      A person moves only within their organization: the unit must be in the
      actor's (`AshPlatform.Changes.OwnTenantReferences`). A person in
      no unit is in no organization, and only the platform operator places them,
      in any organization's unit. So a person changes organization in two acts:
      their administrator takes them out of their unit, and the operator places
      them in the other's.
      """

      accept [:owning_business_unit_id]
      require_atomic? false
      change AshEnterprise.Accounts.Changes.StampUnplaced
    end

    read :unplaced do
      description """
      The active people in no business unit: who waits to be placed. Like every read of
      them, it answers the platform operator alone
      (`AshEnterprise.Security.Checks.UnplacedPeople`).
      """

      filter expr(is_nil(owning_business_unit_id) and lifecycle_status == :active)
      pagination offset?: true, keyset?: true, countable: true, required?: false
    end

    read :get_by_subject do
      description "Get a user by the subject claim in a JWT"
      argument :subject, :string, allow_nil?: false
      get? true
      prepare AshAuthentication.Preparations.FilterBySubject
      prepare AshEnterprise.Accounts.Preparations.ActiveOnly
    end

    update :change_password do
      # Use this action to allow users to change their password by providing
      # their current password and a new password.

      require_atomic? false
      accept []
      argument :current_password, :string, sensitive?: true, allow_nil?: false

      argument :password, :string,
        sensitive?: true,
        allow_nil?: false,
        constraints: [min_length: 8]

      argument :password_confirmation, :string, sensitive?: true, allow_nil?: false

      validate confirm(:password, :password_confirmation)

      validate {AshAuthentication.Strategy.Password.PasswordValidation,
                strategy_name: :password, password_argument: :current_password}

      change {AshAuthentication.Strategy.Password.HashPasswordChange, strategy_name: :password}
    end

    read :sign_in_with_password do
      description "Attempt to sign in using a email and password."
      get? true

      argument :email, :ci_string do
        description "The email to use for retrieving the user."
        allow_nil? false
      end

      argument :password, :string do
        description "The password to check for the matching user."
        allow_nil? false
        sensitive? true
      end

      prepare AshEnterprise.Accounts.Preparations.SignInLockout
      prepare AshEnterprise.Accounts.Preparations.ActiveOnly

      # validates the provided email and password and generates a token
      prepare AshAuthentication.Strategy.Password.SignInPreparation

      metadata :token, :string do
        description "A JWT that can be used to authenticate the user."
        allow_nil? false
      end
    end

    read :sign_in_with_token do
      # In the generated sign in components, we validate the
      # email and password directly in the LiveView
      # and generate a short-lived token that can be used to sign in over
      # a standard controller action, exchanging it for a standard token.
      # This action performs that exchange. If you do not use the generated
      # liveviews, you may remove this action, and set
      # `sign_in_tokens_enabled? false` in the password strategy.

      description "Attempt to sign in using a short-lived sign in token."
      get? true

      argument :token, :string do
        description "The short-lived sign in token."
        allow_nil? false
        sensitive? true
      end

      prepare AshEnterprise.Accounts.Preparations.ActiveOnly

      # validates the provided sign in token and generates a token
      prepare AshAuthentication.Strategy.Password.SignInWithTokenPreparation

      metadata :token, :string do
        description "A JWT that can be used to authenticate the user."
        allow_nil? false
      end
    end

    create :register_with_password do
      description "Register a new user with a email and password."

      argument :email, :ci_string do
        allow_nil? false
      end

      argument :password, :string do
        description "The proposed password for the user, in plain text."
        allow_nil? false
        constraints min_length: 8
        sensitive? true
      end

      argument :password_confirmation, :string do
        description "The proposed password for the user (again), in plain text."
        allow_nil? false
        sensitive? true
      end

      # The register form renders everywhere, but a deployment provisions its
      # accounts: unless self-registration is on, the submission fails here.
      change AshEnterprise.Accounts.Changes.RefuseSelfRegistration

      # Sets the email from the argument
      change set_attribute(:email, arg(:email))

      # Hashes the provided password
      change AshAuthentication.Strategy.Password.HashPasswordChange

      # Generates an authentication token for the user
      change AshAuthentication.GenerateTokenChange

      # validates that the password matches the confirmation
      validate AshAuthentication.Strategy.Password.PasswordConfirmationValidation

      metadata :token, :string do
        description "A JWT that can be used to authenticate the user."
        allow_nil? false
      end
    end

    create :provision_with_password do
      description """
      Creates a user who is already confirmed, for seeding. System actors only.

      `:register_with_password` sends a confirmation email whose link is built
      against the running endpoint, so a mix task that boots only the Repo
      (iron law #23) crashed on it, and a seeded `admin@example.com` could
      never receive it anyway. This action is on the add-on's
      `auto_confirm_actions`, so it sets `confirmed_at` and sends nothing.
      `Validations.ProvisionedBySystemActor` keeps it from being a way round
      confirmation for anyone else. Otherwise it matches registration,
      including the token in the returned user's metadata.
      """

      argument :email, :ci_string do
        allow_nil? false
      end

      argument :password, :string do
        description "The user's initial password, in plain text."
        allow_nil? false
        constraints min_length: 8
        sensitive? true
      end

      validate AshEnterprise.Accounts.Validations.ProvisionedBySystemActor

      change set_attribute(:email, arg(:email))
      change {AshAuthentication.Strategy.Password.HashPasswordChange, strategy_name: :password}
      change {AshAuthentication.GenerateTokenChange, strategy_name: :password}

      metadata :token, :string do
        description "A JWT that can be used to authenticate the user."
        allow_nil? false
      end
    end

    action :request_password_reset_token do
      description "Send password reset instructions to a user if they exist."

      argument :email, :ci_string do
        allow_nil? false
      end

      # creates a reset token and invokes the relevant senders
      run {AshAuthentication.Strategy.Password.RequestPasswordReset, action: :get_active_by_email}
    end

    read :sign_in_with_oidc do
      description """
      Signs in through the deployment's OpenID Connect identity provider (ADR 0071).

      The candidate is the one confirmed, active user whose email the provider asserted;
      the strategy then admits the provider's subject only if it is already linked to that
      user, or links it now when the provider marks the email verified and the user has no
      other link. No user is ever created here. Every attempt is recorded at the `:oidc`
      door. Unusable unless the deployment declares the strategy.
      """

      # One user at most, as for the password sign-in: the email identity is unique.
      get? true

      argument :user_info, :map, allow_nil?: false, sensitive?: true
      argument :oauth_tokens, :map, allow_nil?: false, sensitive?: true

      prepare AshEnterprise.Accounts.Preparations.RecordOidcSignIn
      prepare AshEnterprise.Accounts.Preparations.MatchFederatedAccount
      prepare AshEnterprise.Accounts.Preparations.ActiveOnly
      prepare AshAuthentication.Strategy.OAuth2.SignInPreparation

      metadata :token, :string do
        description "A JWT that can be used to authenticate the user."
        allow_nil? false
      end
    end

    read :sign_in_with_api_key do
      description "Signs in the owner of a live bearer key. A deactivated owner is not found."
      argument :api_key, :string, allow_nil?: false, sensitive?: true
      prepare AshEnterprise.Accounts.Preparations.ActiveOnly
      prepare AshAuthentication.Strategy.ApiKey.SignInPreparation
    end

    read :get_by_email do
      description "Looks up a user by their email"
      get_by :email
    end

    read :get_active_by_email do
      description "Looks up an active user by their email: the lookup behind a password reset."
      get_by :email
      prepare AshEnterprise.Accounts.Preparations.ActiveOnly
    end

    read :asked_to_acknowledge do
      description """
      The people a policy review asks to acknowledge the organization's policies: every
      active user whose home business unit is in the organization. One read, so a role or
      team filter is added here.
      """

      argument :organization_id, :uuid, allow_nil?: false
      prepare AshEnterprise.Accounts.Preparations.AskedToAcknowledge
      prepare build(sort: [email: :asc])
    end

    read :delegate_candidates do
      description """
      The people a task the actor holds may be handed to: its candidates the
      process engine would accept as a delegate, other than the actor; nobody
      for a task they do not hold.
      """

      argument :task_id, :uuid, allow_nil?: false
      prepare AshEnterprise.Accounts.Preparations.DelegateCandidates
      prepare build(sort: [email: :asc])
    end

    update :reset_password_with_token do
      argument :reset_token, :string do
        allow_nil? false
        sensitive? true
      end

      argument :password, :string do
        description "The proposed password for the user, in plain text."
        allow_nil? false
        constraints min_length: 8
        sensitive? true
      end

      argument :password_confirmation, :string do
        description "The proposed password for the user (again), in plain text."
        allow_nil? false
        sensitive? true
      end

      validate AshEnterprise.Accounts.Validations.ActiveUser

      # validates the provided reset token
      validate AshAuthentication.Strategy.Password.ResetTokenValidation

      # validates that the password matches the confirmation
      validate AshAuthentication.Strategy.Password.PasswordConfirmationValidation

      # Hashes the provided password
      change AshAuthentication.Strategy.Password.HashPasswordChange

      # Generates an authentication token for the user
      change AshAuthentication.GenerateTokenChange

      # The reset signs the user in: the admission goes into the audit chain, or
      # the reset fails (`AshEnterprise.Security.AuthenticationAudit`).
      change {AshEnterprise.Accounts.Changes.RecordSignIn, door: :password_reset}
    end

    # The confirmation add-on's action (`confirm_new_user`'s `confirm_action_name`),
    # declared here so it records the admission it makes (`Changes.RecordSignIn`) and its
    # token argument is sensitive, so the audit log does not keep it. Otherwise it is what
    # the add-on generates.
    update :confirm do
      description "Confirms the user's address with the token mailed to it, and signs them in."
      accept [:email]
      require_atomic? false

      argument :confirm, :string do
        allow_nil? false
        public? true
        sensitive? true
      end

      change AshAuthentication.AddOn.Confirmation.ConfirmChange
      change AshAuthentication.GenerateTokenChange
      change {AshEnterprise.Accounts.Changes.RecordSignIn, door: :confirmation}

      metadata :token, :string do
        allow_nil? false
      end
    end
  end

  # The deactivation is generated per lifecycle transition by the platform base, so its
  # guard is declared here rather than inside an action block.
  validations do
    validate AshEnterprise.Accounts.Validations.NotSelf,
      on: :update,
      where: action_is(:deactivate)
  end

  changes do
    change AshEnterprise.Accounts.Changes.RevokeTokensOnDeactivation,
      on: :update,
      where: action_is(:deactivate)

    # `User` is `tenant?: false`, so its audit row is in the chain no sweep reads:
    # the occurrences put the fact in each organization's chain.
    change AshEnterprise.Accounts.Changes.RecordDeactivation,
      on: :update,
      where: action_is(:deactivate)

    # A person placed in an organization or activated is in scope for its policy
    # acknowledgements: their standing is recorded, so they have a finding (CC1.1, CC2.2,
    # CC5.3) from that moment, not from the next publish or signature.
    change AshEnterprise.Compliance.Changes.EnterPolicyScope,
      on: :update,
      where: action_is([:assign_to_business_unit, :activate])
  end

  # Exposed as an ash_ai tool (`list_users`); ADR 0057.
  effects do
    action :read,
      kind: :read,
      read_only?: true,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect
  end

  policies do
    # A user carries no `organization_id`, so a `:global` grant on users alone would reach
    # every tenant's people. Beside the grant union: the person is in the actor's tenant,
    # or in none and the actor is the platform operator.
    # Sign-in and system actors never reach it; their bypasses are declared first. Where
    # the union does not apply (`GrantReach`: an automation principal moving a person)
    # neither does this, or it would be the only policy left and would authorize it.
    policy [
      AshPlatform.Security.Checks.GrantReach,
      action_type([:read, :update, :destroy])
    ] do
      authorize_if AshEnterprise.Security.Checks.OwnTenantRow
    end
  end

  # The `ash_authentication` bypass is not in that block: it is contributed by
  # `AshPlatform.Security.Policies`, which detects the extension. Declaring it
  # here instead would place it *after* the inherited grant union -- policies run
  # in declaration order and the inherited set is injected by `use` -- so the
  # union would forbid the nil actor first and sign-in would collapse to
  # `filter false` before the password was ever checked.

  attributes do
    uuid_primary_key :id

    attribute :email, :ci_string do
      allow_nil? false
      public? true
      # Personal data, which the audit log would otherwise keep in the clear where no
      # shred reaches it (ADR 0024): `Audit.Changes.RedactSensitive` records it as nil.
      sensitive? true
    end

    attribute :hashed_password, :string do
      allow_nil? false
      sensitive? true
    end

    attribute :confirmed_at, :utc_datetime_usec

    attribute :unplaced_on, :utc_datetime_usec do
      description "When the person was taken out of their business unit; empty for one who is in a unit or never was."
    end
  end

  calculations do
    calculate :waiting_since, :utc_datetime_usec, expr(unplaced_on || created_on) do
      public? true
      description "Since when somebody in no business unit has been in none."
    end
  end

  relationships do
    belongs_to :manager, __MODULE__ do
      public? true
      attribute_writable? true
      source_attribute :manager_id

      description """
      The user this one reports to. Dataverse calls this `parentsystemuserid` and
      surfaces it as "Manager".

      Drives hierarchy security in `:manager` mode: a manager reaches records
      owned by their reports without holding any role that names those records.
      """
    end

    has_many :api_keys, AshEnterprise.Accounts.ApiKey do
      destination_attribute :user_id
    end

    has_many :valid_api_keys, AshEnterprise.Accounts.ApiKey do
      destination_attribute :user_id
      filter expr(expires_at > now() and user.lifecycle_status == :active)
    end

    # The user's link to the deployment's identity provider, when they have signed in
    # through it (`AshEnterprise.Accounts.UserIdentity`). Declared here rather than left
    # to the OIDC strategy so the relationship exists whether or not it is configured.
    has_many :identities, AshEnterprise.Accounts.UserIdentity do
      destination_attribute :user_id
    end

    # The units a person may be placed in, of every organization: what the operator picks from
    # (`AshEnterpriseWeb.A2ui.PlacementUI`). Not where the person is.
    has_many :placement_units, AshEnterprise.Accounts.PlacementUnit do
      public? true
      no_attributes? true
    end

    has_many :direct_reports, __MODULE__ do
      public? true
      destination_attribute :manager_id
    end

    belongs_to :position, AshEnterprise.Accounts.Position do
      public? true
      attribute_writable? true

      description """
      The user's node in the job hierarchy. Drives hierarchy security in
      `:position` mode, which -- unlike manager mode -- reaches across business
      units.
      """
    end
  end

  identities do
    identity :unique_email, [:email]
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    # Hashed, so a sign-in identity stays unique and an address maps to the same
    # pseudonym wherever it appears; never a deliverable domain.
    transform(:email, :random_email, engine: "hash", domains: ["example.com"])
    # No production password hash reaches a copy: every account gets the bcrypt hash
    # of a random secret nobody kept, so no production password signs in there.
    transform(:hashed_password, :replace,
      value: "$2b$12$lsHmeiwIX/31Z1sFt1i2JeTShAXzhmfKkV29R3urY6YL9FKhrv7ui"
    )
  end
end
