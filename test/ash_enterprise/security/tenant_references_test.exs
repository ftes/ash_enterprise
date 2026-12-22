defmodule AshEnterprise.Security.TenantReferencesTest do
  @moduledoc """
  A person refers only to rows of their own organization
  (`AshPlatform.Changes.OwnTenantReferences`): an administrator, whose grants are
  `:global`, writes through the ordinary authorized action and names a row of another
  organization, which is refused in the words an id that is nobody's gets.

  The last test is the guard: an id a person may write on any platform resource is either
  a reference the base checks or listed here with the reason it need not be.
  """

  use AshEnterprise.DataCase, async: false

  @moduletag evidence: true

  alias Ash.Resource.Info

  alias AshEnterprise.Accounts.{
    BusinessUnit,
    Position,
    Team,
    TeamMembership,
    User,
    UserIdentity
  }

  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Actions.ReadLicenceText
  alias AshEnterprise.Platform.{Seeder, SystemActor, TenantReferences}

  alias AshEnterprise.Security.{
    AccessGrant,
    AccessRequest,
    ActorContext,
    AgentStartGrant,
    BreakGlassSession,
    Role,
    UserRole
  }

  alias AshEnterprise.Process.Resolver
  alias AshPlatform.Changes.OwnTenantReferences
  alias AshPlatform.Security.ActionReach

  setup do
    %{ours: tenant(), theirs: tenant()}
  end

  # Each tenant has an administrator of its own: the seeder moves a person it already
  # knows by email, and one administrator for both would prove nothing.
  defp tenant do
    n = System.unique_integer([:positive])
    seeded = Seeder.seed_tenant(unique_name: "refs-#{n}", email: "refs-#{n}@example.test")
    id = seeded.organization.id
    in_tenant = [authorize?: false, tenant: id]

    team =
      create!(
        Team,
        :create,
        %{name: "Team", owning_business_unit_id: seeded.business_unit.id},
        in_tenant
      )

    %{
      tenant: id,
      unit: seeded.business_unit,
      role: seeded.role,
      team: team,
      position: create!(Position, :create, %{name: "Position"}, in_tenant),
      user: seeded.user,
      colleague: person(seeded.business_unit),
      admin: ActorContext.attach(seeded.user, ActorContext.build(seeded.user, tenant: id))
    }
  end

  defp person(unit) do
    "person-#{System.unique_integer([:positive])}@example.test"
    |> Seeder.provision_user!("password1234")
    |> place(unit, authorize?: false)
    |> Ash.update!()
  end

  defp place(person, %{id: unit_id}, opts) do
    Ash.Changeset.for_update(
      person,
      :assign_to_business_unit,
      %{owning_business_unit_id: unit_id},
      opts
    )
  end

  defp create!(resource, action, params, opts),
    do: resource |> Ash.Changeset.for_create(action, params, opts) |> Ash.create!()

  defp as(tenant), do: [actor: tenant.admin, tenant: tenant.tenant]

  defp fresh(%User{id: id}), do: Ash.get!(User, id, authorize?: false)

  # What a caller can tell a refusal by.
  defp refusal({:error, %{errors: errors}}),
    do:
      errors
      |> Enum.map(&{&1.__struct__, Map.get(&1, :field), Map.get(&1, :message)})
      |> Enum.sort()

  defp refusal({:ok, _accepted}), do: :accepted

  describe "which organization a person is in" do
    test "an administrator moves nobody into another's", %{ours: ours, theirs: theirs} do
      for person <- [ours.colleague, ours.user] do
        assert [{_, :owning_business_unit_id, "does not exist"}] =
                 person |> place(theirs.unit, actor: ours.admin) |> Ash.update() |> refusal()

        assert ActorContext.build(fresh(person)).organization_id == ours.tenant
      end
    end

    test "naming the other organization on the call changes nothing", ctx do
      assert {:error, _refused} =
               ctx.ours.colleague
               |> place(ctx.theirs.unit, actor: ctx.ours.admin, tenant: ctx.theirs.tenant)
               |> Ash.update()

      assert ActorContext.build(fresh(ctx.ours.colleague)).organization_id == ctx.ours.tenant
    end

    test "nor brings back what a person once held there", %{ours: ours, theirs: theirs} do
      former = person(theirs.unit)

      create!(
        UserRole,
        :assign,
        %{user_id: former.id, role_id: theirs.role.id, scoping_business_unit_id: theirs.unit.id},
        authorize?: false,
        tenant: theirs.tenant
      )

      former = former |> place(ours.unit, authorize?: false) |> Ash.update!()
      assert ActorContext.build(former).grants == %{}

      assert {:error, _} = former |> place(theirs.unit, actor: ours.admin) |> Ash.update()
      assert ActorContext.build(fresh(former)).grants == %{}
    end

    test "within the organization they are moved as before", %{ours: ours} do
      branch =
        create!(
          BusinessUnit,
          :create,
          %{name: "Branch", parent_business_unit_id: ours.unit.id},
          as(ours)
        )

      assert %{owning_business_unit_id: unit} =
               ours.colleague |> place(branch, actor: ours.admin) |> Ash.update!()

      assert unit == branch.id
    end

    test "the platform moves a person between organizations", %{ours: ours, theirs: theirs} do
      for opts <- [[actor: SystemActor.seed()], [authorize?: false]] do
        moved = ours.colleague |> fresh() |> place(theirs.unit, opts) |> Ash.update!()
        assert ActorContext.build(moved).organization_id == theirs.tenant
        moved |> place(ours.unit, authorize?: false) |> Ash.update!()
      end
    end
  end

  # One write through each way authority, tenancy or a record is reached by id, as
  # `{column, resource, action, params}`; `id` is the row named, in the tenant `at`.
  defp writes(ours) do
    scope = %{scoping_business_unit_id: ours.unit.id}
    role = Map.merge(scope, %{user_id: ours.colleague.id, role_id: ours.role.id})
    share = %{principal_type: :user, resource_name: inspect(Team), rights_mask: 1}
    glass = %{reason: "Looking into a report", duration_minutes: 30}
    identity = %{strategy: "oidc", oauth_tokens: %{}}

    [
      {:user_id, UserIdentity, :upsert,
       Map.put(identity, :user_info, %{"sub" => Ash.UUID.generate()}), & &1.colleague.id},
      {:subject_id, BreakGlassSession, :open, Map.put(glass, :approver_id, person(ours.unit).id),
       & &1.colleague.id},
      {:approver_id, BreakGlassSession, :open, Map.put(glass, :subject_id, person(ours.unit).id),
       & &1.colleague.id},
      {:principal_id, AccessGrant, :share, Map.put(share, :record_id, ours.team.id),
       & &1.colleague.id},
      {:principal_id, AccessGrant, :share,
       Map.merge(share, %{record_id: ours.team.id, principal_type: :team}), & &1.team.id},
      {:record_id, AccessGrant, :share, Map.put(share, :principal_id, ours.colleague.id),
       & &1.team.id},
      {:record_id, AccessGrant, :share,
       Map.merge(share, %{principal_id: ours.colleague.id, resource_name: inspect(User)}),
       & &1.user.id},
      {:principal_id, AgentStartGrant, :grant, %{agent_key: "agent", principal_type: :user},
       & &1.colleague.id},
      {:user_id, UserRole, :assign, role, & &1.user.id},
      {:role_id, UserRole, :assign, role, & &1.role.id},
      {:scoping_business_unit_id, UserRole, :assign, role, & &1.unit.id},
      {:requested_role_id, AccessRequest, :submit,
       Map.merge(scope, %{justification: "Needed for the work", requested_role_tier: :standard}),
       & &1.role.id},
      {:owning_business_unit_id, Role, :create, %{name: "Role"}, & &1.unit.id},
      {:owning_business_unit_id, Team, :create, %{name: "Team two"}, & &1.unit.id},
      {:administrator_id, Team, :create,
       %{name: "Team three", owning_business_unit_id: ours.unit.id}, & &1.user.id},
      {:user_id, TeamMembership, :create, %{team_id: ours.team.id}, & &1.user.id},
      {:team_id, TeamMembership, :create, %{user_id: ours.colleague.id}, & &1.team.id},
      {:parent_position_id, Position, :create, %{name: "Position two"}, & &1.position.id}
    ]
  end

  describe "a reference" do
    test "to another organization's row is refused as an id that is nobody's is", ctx do
      for {column, resource, action, params, row} <- writes(ctx.ours) do
        write = fn id ->
          resource
          |> Ash.Changeset.for_create(action, Map.put(params, column, id), as(ctx.ours))
          |> Ash.create()
          |> refusal()
        end

        label = "#{inspect(resource)}.#{action} #{column}"
        theirs = write.(row.(ctx.theirs))

        assert {_, ^column, "does not exist"} = List.keyfind(theirs, column, 1), label
        assert theirs == write.(Ash.UUID.generate()), label
        assert write.(row.(ctx.ours)) == :accepted, label
      end
    end

    test "on an update is held to the same", %{ours: ours, theirs: theirs} do
      for {column, action, row} <- [
            {:manager_id, :assign_manager, & &1.user.id},
            {:position_id, :assign_position, & &1.position.id},
            {:owning_business_unit_id, :assign_to_business_unit, & &1.unit.id}
          ] do
        write = fn id ->
          ours.colleague
          |> fresh()
          |> Ash.Changeset.for_update(action, %{column => id}, actor: ours.admin)
          |> Ash.update()
          |> refusal()
        end

        assert [{_, ^column, "does not exist"}] = refused = write.(row.(theirs))
        assert refused == write.(Ash.UUID.generate())
        assert write.(row.(ours)) == :accepted
      end
    end

    test "to a person whose own state an action looks at says nothing of it", ctx do
      inactive = ctx.theirs.unit |> person() |> deactivate!()
      approver = person(ctx.ours.unit)

      open = fn id ->
        BreakGlassSession
        |> Ash.Changeset.for_create(
          :open,
          %{
            subject_id: id,
            approver_id: approver.id,
            reason: "Looking into a report",
            duration_minutes: 30
          },
          as(ctx.ours)
        )
        |> Ash.create()
        |> refusal()
      end

      assert [{_, :subject_id, "does not exist"}] = refused = open.(inactive.id)
      assert refused == open.(ctx.theirs.user.id)

      assert [{_, :subject_id, "must be an active user"}] =
               open.(deactivate!(ctx.ours.colleague).id)
    end

    test "that leaves a scope out borrows none from the other organization", ctx do
      assign = fn id ->
        UserRole
        |> Ash.Changeset.for_create(
          :assign,
          %{user_id: id, role_id: ctx.ours.role.id},
          as(ctx.ours)
        )
        |> Ash.create()
        |> refusal()
      end

      assert refused = assign.(ctx.theirs.user.id)
      assert refused == assign.(Ash.UUID.generate())
      refute refused == :accepted
    end

    test "made in a person's name is held to it whatever the call's authorization", ctx do
      opts = [authorize?: false, actor: ctx.ours.user, tenant: ctx.ours.tenant]

      assert [{_, :team_id, "does not exist"}] =
               TeamMembership
               |> Ash.Changeset.for_create(
                 :create,
                 %{user_id: ctx.ours.user.id, team_id: ctx.theirs.team.id},
                 opts
               )
               |> Ash.create()
               |> refusal()
    end

    test "is checked on a bulk write, row by row or in one statement", ctx do
      rows =
        for at <- [ctx.ours, ctx.theirs],
            do: %{name: "Under #{at.tenant}", parent_position_id: at.position.id}

      assert %{error_count: 1, errors: [error]} =
               Ash.bulk_create(rows, Position, :create, as(ctx.ours) ++ [return_errors?: true])

      assert [{_, :parent_position_id, "does not exist"}] = refusal({:error, error})

      refute Position
             |> Ash.Query.filter_input(%{parent_position_id: ctx.theirs.position.id})
             |> Ash.exists?(authorize?: false, tenant: ctx.ours.tenant)

      assert %{status: :error} =
               User
               |> Ash.Query.filter_input(%{id: ctx.ours.colleague.id})
               |> Ash.bulk_update(
                 :assign_manager,
                 %{manager_id: ctx.theirs.user.id},
                 actor: ctx.ours.admin,
                 strategy: [:atomic, :atomic_batches, :stream],
                 return_errors?: true
               )
    end
  end

  # Every tenant runs the platform organization's process and decision definitions.
  describe "a definition" do
    setup do
      platform = Seeder.seed_platform_organization()
      Resolver.forget_platform_tenant()
      on_exit(&Resolver.forget_platform_tenant/0)
      %{platform: platform.id}
    end

    test "of the platform organization is everybody's, another organization's is not", ctx do
      for definition <- [AshEnterprise.Bpmn.Definition, AshEnterprise.Decisions.Definition] do
        referring =
          for resource <- platform_resources(),
              {column, ^definition} <- TenantReferences.references(resource),
              do: {resource, column}

        assert referring != []

        key = "shared-#{System.unique_integer([:positive])}"

        [baseline, ours, theirs] =
          for tenant <- [ctx.platform, ctx.ours.tenant, ctx.theirs.tenant] do
            create!(
              definition,
              :create,
              %{key: key, name: key, xml: "<definitions/>"},
              system(tenant)
            ).id
          end

        for {resource, column} <- referring do
          refers? = fn id ->
            resource
            |> Ash.Changeset.new()
            |> Ash.Changeset.set_tenant(ctx.ours.tenant)
            |> Ash.Changeset.force_change_attribute(column, id)
            |> OwnTenantReferences.refers_within_tenant?(column, ctx.ours.admin)
          end

          assert Enum.map([baseline, ours, theirs, Ash.UUID.generate()], refers?) ==
                   [true, true, false, false],
                 "#{inspect(resource)}.#{column}"
        end
      end
    end

    defp system(tenant), do: [actor: SystemActor.process(), tenant: tenant]
  end

  describe "a document in the evidence store" do
    test "of another organization is not read through a record of one's own", ctx do
      [our_version, their_version] =
        for at <- [ctx.ours, ctx.theirs], do: document!("The text of #{at.tenant}", at.tenant)

      clinic = create!(Credentialing.Clinic, :register, %{name: "Clinic"}, as(ctx.ours))

      clinician =
        create!(
          Credentialing.Clinician,
          :register,
          %{first_name: "Ada", last_name: "Example", clinic_id: clinic.id},
          as(ctx.ours)
        )

      credential =
        create!(
          Credentialing.Credential,
          :record,
          %{
            kind: :licence,
            number: "N-1",
            issuer: "A registry",
            expires_on: ~D[2030-01-01],
            clinician_id: clinician.id
          },
          as(ctx.ours)
        )

      file = fn version ->
        Credentialing.LicenceDocument
        |> Ash.Changeset.for_create(
          :file,
          %{
            kind: :certificate,
            title: "Certificate",
            document_version_id: version,
            credential_id: credential.id
          },
          as(ctx.ours)
        )
        |> Ash.create()
      end

      assert [{_, :document_version_id, "does not exist"}] =
               refused = refusal(file.(their_version))

      assert refused == refusal(file.(Ash.UUID.generate()))
      assert {:ok, document} = file.(our_version)

      assert [%{text: text}] = ReadLicenceText.atoms(document)
      assert text =~ ctx.ours.tenant
      assert [] = ReadLicenceText.atoms(%{document | document_version_id: their_version})
    end
  end

  defp document!(text, tenant) do
    sha256 = "sha256:" <> Base.encode16(:crypto.hash(:sha256, text), case: :lower)

    {:ok, %{version: version}} =
      AshEvidence.Domain.keep_atoms(
        "text",
        text,
        sha256,
        "tenant-references",
        AshEvidence.Atomize.lines(text),
        tenant: tenant
      )

    version.id
  end

  defp deactivate!(person),
    do:
      person
      |> fresh()
      |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false)
      |> Ash.update!()

  # --- the guard ------------------------------------------------------------------------

  # Ids a person may hand a create or an update that the base does not check, by why. Before
  # adding one, look at what reads it: a column that gives access, moves a row, or is followed
  # without a tenant belongs in `TenantReferences` instead.
  @unchecked %{
    "no tenant's: reference data everyone shares" => [
      {AshEnterprise.Accounts.Organization, [:base_currency_id, :languagelocale_id]}
    ],
    "the action reads the row it names in the write's own tenant, and refuses without it" => [
      {AshEnterprise.Accounts.Offboarding, [:occurrence_id]},
      {AshEnterprise.Compliance.RuleTrial, [:rule_set_revision_id]},
      {AshEnterprise.Execution.Invocation, [:of]},
      {AshEnterprise.Execution.Run, [:mission_id]},
      {AshEnterprise.Induction.Verdict, [:case_ref]},
      {AshEnterprise.Mdm.Mapping, [:from_mapping_id]},
      {AshEnterprise.Mdm.MatchRuleSet, [:from_rule_set_id]},
      {AshEnterprise.Planning.Run, [:binding_id]},
      {AshEnterprise.Quality.Suite, [:result_id]},
      {AshEnterprise.Quality.SuiteRun, [:agent_version_id, :release_manifest_id]},
      {AshEnterprise.SystemOne.HumanVerdict, [:judgment_id]}
    ],
    "recorded, and whatever follows it reads the row's own tenant" => [
      {AshEnterprise.Assistant.Turn, [:source_scope_ids]},
      {AshEnterprise.Bpmn.HumanTask,
       [:assignee_id, :decided_by_id, :excluded_principal_ids, :subject_id]},
      {AshEnterprise.Bpmn.Instance, [:superseded_by_instance_id]},
      {AshEnterprise.Bpmn.ProcessEvent, [:task_id, :token_id]},
      {AshEnterprise.Bpmn.Redrive, [:failed_dispatch_id]},
      {AshEnterprise.Bpmn.Subscription, [:definition_id]},
      {AshEnterprise.Bpmn.TaskCandidate, [:principal_id]},
      {AshEnterprise.Bpmn.Token, [:fork_id, :parent_token_id]},
      {AshEnterprise.BusinessEvents.Ledger, [:supersedes_event_id]},
      {AshEnterprise.BusinessEvents.Ledger.SimulationEvent, [:supersedes_event_id]},
      {AshEnterprise.Canonical.CommitmentScan, [:source_id]},
      {AshEnterprise.Canonical.Person, [:golden_id, :statement_source_object_id, :survivor_id]},
      {AshEnterprise.Canonical.Task, [:origin_id]},
      {AshEnterprise.Documents.PaperDraft, [:applied_by_invocation_id]},
      {AshEnterprise.Flags.Flag, [:business_unit_ids, :team_ids, :user_ids]},
      {AshEnterprise.Forecast.ForecastReview, [:run_id]},
      {AshEnterprise.Forecast.ForecastRun, [:spec_id]},
      {AshEnterprise.Lineage.Job, [:last_job_run_id, :last_lineage_run_id]},
      {AshEnterprise.Lineage.Run, [:correlation_id]},
      {AshEnterprise.Mdm.AttributeAssertion, [:golden_id, :retracts_id]},
      {AshEnterprise.Mdm.MappingProposal, [:mapping_id]},
      {AshEnterprise.Mdm.MatchCandidate, [:other_golden_id]},
      {AshEnterprise.Mdm.SourceIdentity, [:golden_id]},
      {AshEnterprise.Mdm.StagedRecord, [:batch_id]},
      {AshEnterprise.Planning.Candidate, [:applied_by_invocation_id]},
      {AshEnterprise.Process.Binding, [:bound_by_id, :target_id]},
      {AshEnterprise.Security.AccessRequest, [:granted_user_role_id]},
      {AshEnterprise.Signatures.Request, [:occurrence_id, :user_id]},
      {AshEnterprise.SystemOne.BandTableCertification, [:calibration_run_id]},
      {AshEnterprise.SystemOne.Banding,
       [:correlation_id, :decision_evaluation_id, :observation_ids]},
      {AshEnterprise.SystemOne.CalibrationSample, [:observation_id]},
      {AshEnterprise.SystemOne.EvidenceAssertion, [:evaluation_id, :observation_ids, :packet_id]},
      {AshEnterprise.SystemOne.FilterExecution, [:proposal_id]},
      {AshEnterprise.SystemOne.FilterProposal, [:root_id, :supersedes_id]},
      {AshEnterprise.SystemOne.Judgment, [:correlation_id, :shadow_of]}
    ],
    "no person writes it: the sign-in record and the materialiser, which no grant reaches" => [
      {AshEnterprise.Security.AuthenticationEvent, [:user_id]},
      {AshEnterprise.SystemOne.Fact, [:admission_id]}
    ],
    "a landing no tenant owns; only its source and when it was fetched are read from it" => [
      {AshEnterprise.Mdm.StagedRecord, [:source_record_id]}
    ]
  }

  @listed for {_why, columns} <- @unchecked,
              {resource, names} <- columns,
              name <- names,
              into: MapSet.new(),
              do: {resource, name}

  test "an id a person may write is a checked reference, or is listed with why it need not be" do
    unlisted =
      for resource <- platform_resources(),
          checked = TenantReferences.references(resource),
          action <- Info.actions(resource),
          action.type in [:create, :update],
          ActionReach.grants?(resource, action),
          # AshEvents' own, which restate an event during a replay.
          not String.starts_with?(to_string(action.name), "ash_events_replay"),
          column <- ids(resource, action),
          not Map.has_key?(checked, column),
          column not in own_columns(resource),
          not MapSet.member?(@listed, {resource, column}),
          uniq: true,
          do: {resource, column}

    assert unlisted == []
  end

  test "every platform resource carries the check, and nothing listed is stale" do
    carrying = fn resource ->
      Enum.any?(
        Info.changes(resource),
        &match?(%{change: {OwnTenantReferences, _}}, &1)
      )
    end

    assert Enum.reject(platform_resources(), carrying) == []

    for {resource, column} <- @listed do
      written =
        for action <- Info.actions(resource),
            action.type in [:create, :update],
            do: ids(resource, action)

      assert column in List.flatten(written), "#{inspect(resource)}.#{column} is not written"
      refute Map.has_key?(TenantReferences.references(resource), column)
    end
  end

  defp platform_resources do
    for domain <- Application.fetch_env!(:ash_enterprise, :ash_domains),
        resource <- Ash.Domain.Info.resources(domain),
        AshPlatform.SystemAttributes in Spark.extensions(resource),
        # It writes no row: each write is an action of its source, which carries the check.
        AshStrangler.Facade not in Spark.extensions(resource),
        uniq: true,
        do: resource
  end

  defp ids(resource, action) do
    for(name <- action.accept, id?(Info.attribute(resource, name).type), do: name) ++
      for argument <- action.arguments, id?(argument.type), do: argument.name
  end

  defp id?({:array, type}), do: id?(type)
  defp id?(type), do: type in [Ash.Type.UUID, Ash.Type.UUIDv7]

  # The row's own id, and who wrote it.
  defp own_columns(resource) do
    Info.primary_key(resource) ++
      [:created_by_id, :modified_by_id, :created_on_behalf_by_id, :modified_on_behalf_by_id]
  end
end
