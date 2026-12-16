defmodule AshEnterprise.Platform.DemoData do
  @moduledoc """
  A populated tenant: a business-unit tree, people spread across it, teams, and
  roles that grant something real.

  ## Why this exists separately from `Seeder`

  `AshEnterprise.Platform.Seeder` provisions the *minimum viable* tenant — one
  organization, one root business unit, one Administrator, one role. That is the
  right thing for a first run and for tests, because every extra row is a row a
  test has to account for.

  It is the wrong thing for looking at the application. A hierarchy resource with
  one node demonstrates no hierarchy; a security model with one role and one user
  demonstrates no scoping. Most of what this platform argues for — grant depth
  over a business-unit subtree, teams owning records alongside users, policies
  that differ per actor — is invisible until there is a second row to compare
  against. So this module exists to make those claims *visible* rather than
  merely true.

  ## What it does not do

  Nothing here is special-cased for display. Every record is created through the
  same actions the application exposes, so the business units get their
  materialized path from `MaintainBusinessUnitPath`, the roles' grants go through
  `RolePrivilege`, and the users are registered rather than inserted. If this
  produces a screen that looks wrong, the screen is wrong.

  Idempotent by name: running it twice leaves one copy of everything, so it is
  safe to re-run against a tenant that has already been populated.
  """

  require Ash.Query

  alias AshEnterprise.Accounts
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.StarterRoles
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security

  @typedoc """
  A demo person: their `AshEnterprise.Accounts.User`, carrying the tenant they were seeded
  into as `organization_id`. A user has no tenant attribute of its own, so the struct with
  that key added is no longer `AshEnterprise.Accounts.User.t()`.
  """
  @type person :: %{
          required(:__struct__) => Accounts.User,
          required(:organization_id) => Ash.UUID.t(),
          optional(atom()) => term()
        }

  # The tree. Depth two on one branch and depth one on the others, because a
  # uniform tree does not show that depth is what grant scope is measured in.
  @divisions [
    {"Engineering", ["Platform", "Product"]},
    {"Operations", ["Vendor management"]},
    {"Finance", []}
  ]

  # Spread deliberately: two people in one unit so ownership is not a bijection
  # with business units, and one unit (Finance) with a single person so a
  # narrowly scoped grant has something to fail to reach.
  @people [
    {"dana@example.com", "Platform"},
    {"ravi@example.com", "Platform"},
    {"mei@example.com", "Product"},
    {"tomasz@example.com", "Product"},
    {"aisha@example.com", "Engineering"},
    {"jonas@example.com", "Vendor management"},
    {"priya@example.com", "Vendor management"},
    {"soren@example.com", "Operations"},
    {"beatriz@example.com", "Finance"}
  ]

  @teams [
    {"Platform on-call", "Engineering"},
    {"Vendor review", "Vendor management"},
    {"Finance approvals", "Finance"}
  ]

  @doc "The addresses of the people `populate/1` creates."
  @spec emails() :: [String.t()]
  def emails, do: Enum.map(@people, &elem(&1, 0))

  @doc """
  Populate `organization_id`'s tenant with demo records.

  Returns a map of what now exists, counted rather than listed — the caller is a
  mix task printing a summary, not something that needs the records.
  """
  @spec populate(Ash.UUID.t(), keyword()) :: map
  def populate(organization_id, opts \\ []) do
    password = Keyword.get_lazy(opts, :password, &Seeder.default_password!/0)
    actor = SystemActor.seed()
    tenant = organization_id

    root = root_business_unit!(tenant, actor)
    units = create_divisions(root, tenant, actor)
    users = create_people(units, root, tenant, password)
    teams = create_teams(units, root, tenant, actor)
    roles = create_roles(root, tenant, actor)

    assign_roles(users, roles, units, tenant, actor)

    %{
      business_units: map_size(units),
      users: length(users),
      teams: length(teams),
      roles: length(roles)
    }
  end

  @doc """
  The platform privileges for `rights`, each `{resource_module, access_right}`: what a demo
  role is granted (`ensure_role!/7`).
  """
  @spec privileges_for([{module() | String.t(), atom()}]) :: [Security.Privilege.t()]
  def privileges_for(rights) do
    wanted =
      MapSet.new(rights, fn {resource, right} ->
        {if(is_binary(resource), do: resource, else: inspect(resource)), right}
      end)

    Security.Privilege
    |> Ash.read!(actor: SystemActor.seed())
    |> Enum.filter(&MapSet.member?(wanted, {&1.resource_name, &1.access_right}))
  end

  @doc "The tenant's root business unit."
  @spec root_business_unit!(Ash.UUID.t(), term()) :: Accounts.BusinessUnit.t()
  def root_business_unit!(tenant, actor) do
    Accounts.BusinessUnit
    |> Ash.Query.filter(is_nil(parent_business_unit_id))
    |> Ash.read_one!(actor: actor, tenant: tenant)
  end

  # Returns %{name => business_unit}, including the root, so later steps can
  # place a record by the name they were declared with.
  defp create_divisions(root, tenant, actor) do
    Enum.reduce(@divisions, %{root.name => root}, fn {division, children}, acc ->
      unit = upsert_business_unit(division, root, tenant, actor)

      Enum.reduce(children, Map.put(acc, division, unit), fn child, acc ->
        Map.put(acc, child, upsert_business_unit(child, unit, tenant, actor))
      end)
    end)
  end

  defp upsert_business_unit(name, parent, tenant, actor) do
    existing =
      Accounts.BusinessUnit
      |> Ash.Query.filter(name == ^name)
      |> Ash.read_one!(actor: actor, tenant: tenant)

    existing ||
      Accounts.BusinessUnit
      |> Ash.Changeset.for_create(
        :create,
        %{name: name, parent_business_unit_id: parent.id},
        actor: actor,
        tenant: tenant
      )
      |> Ash.create!()
  end

  # People are created through `Seeder.provision_user!/2` rather than a seed
  # insert: it runs the action that hashes, and a demo tenant whose people
  # cannot sign in is a demo that stops at the first click. Not through
  # `:register_with_password`, which sends a confirmation email built against
  # the endpoint that `mix ash_enterprise.demo` does not start.
  defp create_people(units, root, tenant, password) do
    Enum.map(@people, fn {email, unit_name} ->
      ensure_user!(email, Map.get(units, unit_name, root), tenant, password)
    end)
  end

  @doc """
  A demo person who can sign in with the demo password, placed in `unit`: provisioned
  the first time, found by email after that. Shared with the other demo seeds
  (`AshEnterprise.Credentialing.DemoData`).
  """
  @spec ensure_user!(String.t(), Accounts.BusinessUnit.t(), Ash.UUID.t(), String.t()) ::
          person()
  def ensure_user!(email, unit, tenant, password \\ Seeder.default_password!()) do
    existing =
      Accounts.User
      |> Ash.Query.filter(email == ^email)
      |> Ash.read_one!(authorize?: false)

    user = existing || Seeder.provision_user!(email, password)

    user
    |> Ash.Changeset.for_update(
      :assign_to_business_unit,
      %{owning_business_unit_id: unit.id},
      authorize?: false
    )
    |> Ash.update!()
    |> Map.put(:organization_id, tenant)
  end

  defp create_teams(units, root, tenant, actor) do
    Enum.map(@teams, fn {name, unit_name} ->
      unit = Map.get(units, unit_name, root)

      existing =
        Accounts.Team
        |> Ash.Query.filter(name == ^name)
        |> Ash.read_one!(actor: actor, tenant: tenant)

      existing ||
        Accounts.Team
        |> Ash.Changeset.for_create(
          :create,
          %{name: name, owning_business_unit_id: unit.id},
          actor: actor,
          tenant: tenant
        )
        |> Ash.create!()
    end)
  end

  # Each role grants something, and the first three differ in *depth* rather than
  # only in which privileges they hold -- depth is the part of this model that a
  # list of role names cannot show. All four are recipes: the Builder's grants,
  # including the capability, are what make a person a builder.
  defp create_roles(root, tenant, actor) do
    privileges = Ash.read!(Security.Privilege, actor: actor)

    # Not the MDM egress grant: its `read` verb authorizes a departure of the
    # tenant's golden records (ADR 0054), which an auditor that "changes
    # nothing" must not be handed by sweeping up every read. Nor a secured
    # column's privilege ("Resource#field"): a column is secured so that it is
    # granted by name, and "every read" is a sweep, not a name. Nor the builder
    # capability: reading everything is not building, and the Builder recipe is
    # a separate role.
    reads =
      Enum.filter(
        privileges,
        &(&1.access_right == :read and &1.resource_name != inspect(AshEnterprise.Mdm.Egress) and
            not String.contains?(&1.resource_name, "#") and
            not Security.Privilege.builder_only?(&1.resource_name))
      )

    people_writes =
      Enum.filter(privileges, fn privilege ->
        privilege.access_right in [:read, :write] and
          privilege.resource_name in [
            "AshEnterprise.Accounts.User",
            "AshEnterprise.Accounts.Team"
          ]
      end)

    [
      ensure_role!(
        "Auditor",
        "Reads everything in the tenant and changes nothing.",
        reads,
        :global,
        root,
        tenant,
        actor
      ),
      ensure_role!(
        "Team lead",
        "Manages people and teams within their own business unit and below.",
        people_writes,
        :deep,
        root,
        tenant,
        actor
      ),
      ensure_role!(
        "Support desk",
        "Reads people and teams in their own business unit only.",
        Enum.filter(people_writes, &(&1.access_right == :read)),
        :local,
        root,
        tenant,
        actor
      ),
      # The builder recipe's grants, including the builder capability itself
      # (`AshEnterprise.Security.Privilege.builder_capability/0`). A person holds
      # it through this role; no page checks the role's name.
      ensure_role!(
        StarterRoles.fetch!(:builder).name,
        "Builds processes, decisions and recipes, and follows their runs in the execution explorer.",
        privileges_for(StarterRoles.fetch!(:builder).grants),
        :global,
        root,
        tenant,
        actor
      )
    ]
  end

  @doc """
  A demo role, found by name or created with a grant on each of `privileges` at
  `depth`. A role that would have no grant raises. Shared with the other demo seeds.
  """
  @spec ensure_role!(
          String.t(),
          String.t(),
          [Security.Privilege.t()],
          atom(),
          Accounts.BusinessUnit.t(),
          Ash.UUID.t(),
          term()
        ) :: Security.Role.t()
  def ensure_role!(name, description, privileges, depth, root, tenant, actor) do
    existing =
      Security.Role
      |> Ash.Query.filter(name == ^name)
      |> Ash.read_one!(actor: actor, tenant: tenant)

    role =
      existing ||
        Security.Role
        |> Ash.Changeset.for_create(
          :create,
          %{name: name, description: description, owning_business_unit_id: root.id},
          actor: actor,
          tenant: tenant
        )
        |> Ash.create!()

    if is_nil(existing) do
      # The Seeder raises rather than produce a role with no grants, on the
      # grounds that it looks configured and reaches nothing. The same applies
      # here for the same reason.
      grantable = Enum.filter(privileges, &grantable_at?(&1, depth))

      if grantable == [] do
        raise "demo role #{inspect(name)} would have no grants at depth #{inspect(depth)}"
      end

      for privilege <- grantable do
        Security.RolePrivilege
        |> Ash.Changeset.for_create(
          :create,
          %{role_id: role.id, privilege_id: privilege.id, depth: depth},
          actor: actor,
          tenant: tenant
        )
        |> Ash.create!()
      end
    end

    role
  end

  # Total over the security model's four depths, failing loud on anything
  # else for the same reason as the raise above. :basic is a real depth in
  # the grant model (a role reaching only the holder) — the demo's three
  # roles are simply never granted at it.
  defp grantable_at?(privilege, depth) do
    Map.fetch!(
      %{
        global: privilege.can_be_global,
        deep: privilege.can_be_deep,
        local: privilege.can_be_local,
        basic: privilege.can_be_basic
      },
      depth
    )
  end

  # Scoped to the holder's own unit, not the root: a role assigned at the root
  # reaches the whole tenant regardless of its depth, which would hide the very
  # distinction the roles were built to show.
  defp assign_roles(users, roles, units, tenant, actor) do
    [auditor, team_lead, support, builder] = roles

    pairs = [
      {Enum.find(users, &(&1.email |> to_string() == "aisha@example.com")), team_lead,
       units["Engineering"]},
      # The team lead who also builds: two grants on one person, so the launcher's
      # Builders view is visibly a *recipe* rather than a job title.
      {Enum.find(users, &(&1.email |> to_string() == "aisha@example.com")), builder,
       units["Engineering"]},
      {Enum.find(users, &(&1.email |> to_string() == "soren@example.com")), team_lead,
       units["Operations"]},
      {Enum.find(users, &(&1.email |> to_string() == "beatriz@example.com")), auditor,
       units["Finance"]},
      {Enum.find(users, &(&1.email |> to_string() == "priya@example.com")), support,
       units["Vendor management"]}
    ]

    for {user, role, unit} <- pairs, user && unit do
      ensure_user_role!(user, role, unit, tenant, actor)
    end

    :ok
  end

  @doc "Assigns `role` to `user`, scoped to `unit`, unless they already hold it."
  @spec ensure_user_role!(
          Accounts.User.t() | person(),
          Security.Role.t(),
          Accounts.BusinessUnit.t(),
          Ash.UUID.t(),
          term()
        ) :: Security.UserRole.t()
  def ensure_user_role!(user, role, unit, tenant, actor) do
    Seeder.assign_role(user, role,
      tenant: tenant,
      actor: actor,
      scoping_business_unit_id: unit.id
    )
  end

  @doc """
  The steward queue's demo data: `count` review-banded match candidates, the
  same seven production actions the browser fixture
  (`AshEnterprise.Mdm.TestSupport.staged_candidate!/4`) performs, in the same
  order, under `tenant:` and `authorize?: false` (a seeder is machinery, not a
  person), returning the candidates oldest first. `opts[:prefix]` names the
  first candidate's staged record; the rest number from it.
  """
  def review_candidates(tenant, admin, count, opts \\ []) when count >= 1 do
    prefix = Keyword.get(opts, :prefix, "Cand")

    mapping =
      AshEnterprise.Mdm.Mapping
      |> Ash.Changeset.for_create(:draft,
        direction: :ingress,
        source: "manual_csv",
        stream: "acme_contacts",
        target_resource: "AshEnterprise.Canonical.Person",
        field_rules: person_field_rules(),
        observed_schema: %{"Email" => %{}, "Full Name" => %{}}
      )
      |> Ash.create!(tenant: tenant, authorize?: false)

    mapping =
      mapping
      |> Ash.Changeset.for_update(:validate, %{}, tenant: tenant, authorize?: false)
      |> Ash.update!(tenant: tenant, authorize?: false)
      |> Ash.reload!(tenant: tenant, authorize?: false)
      |> Ash.Changeset.for_update(:activate, %{activation_note: "demo seeder"},
        actor: admin,
        tenant: tenant,
        authorize?: false
      )
      |> Ash.update!(tenant: tenant, authorize?: false)

    rule_set = review_rule_set!(tenant)

    Enum.map(1..count, fn n ->
      name = "#{prefix} #{n}"
      email = "cand-#{n}-#{System.unique_integer([:positive])}@example.test"

      golden =
        AshEnterprise.Canonical.Person
        |> Ash.Changeset.for_create(:upsert_from_source, %{
          name: name <> " Existing",
          email: nil,
          owner_id: admin.id,
          owning_business_unit_id: admin.owning_business_unit_id
        })
        |> Ash.create!(tenant: tenant, authorize?: false)

      {:ok, source_record} =
        AshEnterprise.Mdm.Landing.land_row(
          tenant,
          "acme_contacts",
          %{"Full Name" => name, "Email" => email},
          row_key: "cand-#{System.unique_integer([:positive])}"
        )

      batch =
        AshEnterprise.Mdm.ImportBatch
        |> Ash.Changeset.for_create(
          :open,
          %{mapping_id: mapping.id, source_slug: "acme_contacts"},
          tenant: tenant,
          authorize?: false
        )
        |> Ash.create!(tenant: tenant, authorize?: false)

      staged =
        AshEnterprise.Mdm.StagedRecord
        |> Ash.Changeset.for_create(:stage, %{
          batch_id: batch.id,
          source_record_id: source_record.id,
          mapped: %{"name" => name, "email" => email}
        })
        |> Ash.create!(tenant: tenant, authorize?: false)

      AshEnterprise.Mdm.MatchCandidate
      |> Ash.Changeset.for_create(:create, %{
        staged_record_id: staged.id,
        golden_resource: "AshEnterprise.Canonical.Person",
        golden_id: golden.id,
        score: Decimal.new("0.72"),
        explanation: %{
          "email_exact" => %{"w" => "0.2", "c" => "0", "missing" => true},
          "name_fuzzy" => %{
            "w" => "0.8",
            "c" => "0.9",
            "detail" => %{"similarity" => "0.9", "min" => "0.85"}
          }
        },
        rule_set_hash: rule_set.content_hash
      })
      |> Ash.create!(tenant: tenant, authorize?: false)
      |> then(fn candidate ->
        candidate
        |> Ash.Changeset.for_update(:update, %{band: :review}, tenant: tenant, authorize?: false)
        |> Ash.update!(tenant: tenant, authorize?: false)
      end)
    end)
  end

  # The rules the demo pairs' explanation names, so the steward reads what
  # agreed in words. A draft: it scores nothing and never replaces the
  # tenant's active rules. Reused when it already exists.
  @review_rules [
    %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
    %{
      "name" => "name_fuzzy",
      "kind" => "fuzzy",
      "field" => "name",
      "algorithm" => "jaro",
      "min" => 0.85,
      "weight" => 4.0
    }
  ]

  defp review_rule_set!(tenant) do
    golden = "AshEnterprise.Canonical.Person"

    AshEnterprise.Mdm.MatchRuleSet
    |> Ash.Query.filter(golden_resource == ^golden)
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> Enum.find(&(&1.rules == @review_rules)) ||
      AshEnterprise.Mdm.MatchRuleSet
      |> Ash.Changeset.for_create(:draft, %{golden_resource: golden, rules: @review_rules},
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!(tenant: tenant, authorize?: false)
  end

  # The mapping's field rules for the demo queue: the same person rules the
  # browser fixture drafts, written out so the seeder needs no test support.
  defp person_field_rules do
    [
      %{"path" => "Email", "target" => "email", "op" => "trim", "args" => %{}},
      %{"path" => "Full Name", "target" => "name", "op" => "identity", "args" => %{}}
    ]
  end
end
