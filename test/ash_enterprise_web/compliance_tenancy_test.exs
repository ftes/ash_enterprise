defmodule AshEnterpriseWeb.ComplianceTenancyTest do
  @moduledoc """
  A tenant's administrator reads that tenant's compliance rows and the shared ones, and no
  other tenant's, on every compliance surface and by id. A direct call writes that tenant's
  rows only: not another tenant's, and not a shared one.

  The compliance resources carry an `organization_id` but no multitenancy, and their modules
  are `ash_compliance`'s. The scope is the package's one read policy, answered by
  `AshEnterprise.Compliance.ReadScope`. The door (`compliance_surfaces_test.exs`) says who may
  look at compliance at all; this says at whose.
  """

  use AshEnterprise.DataCase, async: false

  alias AshCompliance.Resources
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces.Records

  alias AshEnterpriseWeb.A2ui.{
    CatalogUI,
    ComplianceEvaluationUI,
    FindingUI,
    PolicyBundleUI,
    ProfileUI,
    RuleSetRevisionUI
  }

  setup do
    ours = tenant()
    theirs = tenant()

    %{
      ours: ours,
      theirs: theirs,
      our_rows: rows(ours.tenant),
      their_rows: rows(theirs.tenant),
      shared: shared_rows()
    }
  end

  test "the package asks this application whose rows an actor reads" do
    assert AshCompliance.ReadScope.configured() == AshEnterprise.Compliance.ReadScope
  end

  test "and asks it whose rows an actor writes" do
    assert AshCompliance.WriteScope.configured() == AshEnterprise.Compliance.ReadScope
  end

  defp tenant do
    n = System.unique_integer([:positive])

    # An email of its own: the seeder moves a person it already knows, and one
    # administrator for both tenants would prove nothing.
    seeded =
      AshEnterprise.Platform.Seeder.seed_tenant(
        unique_name: "comp-tenancy-#{n}",
        email: "comp-tenancy-#{n}@example.test"
      )

    id = seeded.organization.id

    %{
      tenant: id,
      admin: ActorContext.attach(seeded.user, ActorContext.build(seeded.user, tenant: id))
    }
  end

  defp stranger do
    AshEnterprise.Accounts.User
    |> Ash.Changeset.for_create(
      :register_with_password,
      %{
        email: "no-org-#{System.unique_integer([:positive])}@example.com",
        password: "password1234",
        password_confirmation: "password1234"
      },
      authorize?: false
    )
    |> Ash.create!()
  end

  # One row on each surface, keyed by the surface that lists it.
  defp rows(organization_id) do
    n = System.unique_integer([:positive])
    seed = &Ash.Seed.seed!(&1, Map.put(&2, :organization_id, organization_id))

    %{
      FindingUI =>
        seed.(Resources.Finding, %{control_id: "C1", subject_type: "user", subject_id: "s#{n}"}),
      ComplianceEvaluationUI =>
        seed.(Resources.ComplianceEvaluation, %{
          bundle_hash: "h#{n}",
          evaluator: "test",
          outcome: :compliant,
          fact_snapshot_hash: "f#{n}",
          evaluated_at: DateTime.utc_now()
        }),
      PolicyBundleUI =>
        seed.(Resources.PolicyBundle, %{
          rules_json: "{}",
          content_hash: "h#{n}",
          manifest_revision: "1",
          compiler_version: "1",
          status: :active
        }),
      RuleSetRevisionUI => seed.(Resources.RuleSetRevision, rule_set(n)),
      CatalogUI => seed.(Resources.Catalog, %{name: "catalog #{n}"}),
      ProfileUI => seed.(Resources.Profile, %{name: "profile #{n}"})
    }
  end

  defp shared_rows do
    n = System.unique_integer([:positive])

    %{
      RuleSetRevisionUI => Ash.Seed.seed!(Resources.RuleSetRevision, rule_set(n)),
      CatalogUI => Ash.Seed.seed!(Resources.Catalog, %{name: "shared catalog #{n}"}),
      ProfileUI => Ash.Seed.seed!(Resources.Profile, %{name: "shared profile #{n}"})
    }
  end

  defp rule_set(n) do
    %{name: "rules #{n}", layer: :tenant_supplement, rules_json: "{}", content_hash: "h#{n}"}
  end

  for ui <- [
        FindingUI,
        ComplianceEvaluationUI,
        PolicyBundleUI,
        RuleSetRevisionUI,
        CatalogUI,
        ProfileUI
      ] do
    test "#{inspect(ui)} lists the reader's own rows and not another tenant's", ctx do
      ids = listed(unquote(ui), ctx.ours)

      assert ctx.our_rows[unquote(ui)].id in ids
      refute ctx.their_rows[unquote(ui)].id in ids

      if shared = ctx.shared[unquote(ui)], do: assert(shared.id in ids)
    end
  end

  test "a deep link opens the reader's own catalog and a shared one, not another tenant's", ctx do
    assert {:ok, _} = Records.open(:catalogs, ctx.our_rows[CatalogUI].id, ctx.ours.admin)
    assert {:ok, _} = Records.open(:catalogs, ctx.shared[CatalogUI].id, ctx.ours.admin)

    assert {:error, :not_found} =
             Records.open(:catalogs, ctx.their_rows[CatalogUI].id, ctx.ours.admin)
  end

  test "a lookup by id finds no other tenant's row, whatever tenant the call names", ctx do
    for {_ui, row} <- ctx.their_rows, tenant <- [ctx.ours.tenant, ctx.theirs.tenant, nil] do
      assert nil == get(row, actor: ctx.ours.admin, tenant: tenant)
    end

    for {_ui, row} <- ctx.our_rows do
      assert get(row, actor: ctx.ours.admin, tenant: ctx.ours.tenant)
    end
  end

  test "a person of no organization, and nobody, read no row", ctx do
    stranger = stranger()

    for rows <- [ctx.our_rows, ctx.shared], {_ui, row} <- rows do
      assert nil == get(row, actor: stranger)
      assert nil == get(row, actor: nil)
    end
  end

  test "machinery reads every tenant's", ctx do
    for rows <- [ctx.our_rows, ctx.their_rows], {_ui, row} <- rows do
      assert get(row, actor: SystemActor.process())
      assert get(row, authorize?: false)
    end
  end

  describe "a direct call" do
    test "creates a row of the caller's organization, and no other", ctx do
      opts = [actor: ctx.ours.admin, tenant: ctx.ours.tenant]

      for {resource, action, input} <- creates() do
        before = count(resource)

        # Another organization's, a shared one, and the caller's own.
        for organization <- [ctx.theirs.tenant | shareable(resource)] do
          assert {:error, %Ash.Error.Forbidden{}} =
                   create(resource, action, Map.put(input, :organization_id, organization), opts)
        end

        # Naming the other organization as the call's tenant changes nothing.
        assert {:error, %Ash.Error.Forbidden{}} =
                 create(
                   resource,
                   action,
                   Map.put(input, :organization_id, ctx.theirs.tenant),
                   Keyword.put(opts, :tenant, ctx.theirs.tenant)
                 )

        assert count(resource) == before

        assert {:ok, %{organization_id: organization}} = create(resource, action, input, opts)
        assert organization == ctx.ours.tenant
      end
    end

    test "changes the caller's own row, and not another organization's or a shared one", ctx do
      admin = ctx.ours.admin

      for {ui, action} <- [{PolicyBundleUI, :retire}, {RuleSetRevisionUI, :validate}] do
        assert {:error, refused} = change(ctx.their_rows[ui], action, actor: admin)
        assert [%Ash.Error.Query.NotFound{}] = refused.errors
        assert unchanged?(ctx.their_rows[ui])
      end

      shared = ctx.shared[RuleSetRevisionUI]
      assert {:error, _refused} = change(shared, :validate, actor: admin)
      assert unchanged?(shared)

      assert {:ok, %{status: :retired}} =
               change(ctx.our_rows[PolicyBundleUI], :retire, actor: admin)
    end

    test "adds nothing to another organization's catalog, or to a shared one", ctx do
      for %{id: id} <- [ctx.their_rows[CatalogUI], ctx.shared[CatalogUI]] do
        assert {:error, _refused} =
                 create(
                   Resources.CatalogVersion,
                   :create,
                   %{catalog_id: id, version: "9", content_hash: "h9"},
                   actor: ctx.ours.admin
                 )
      end

      assert count(Resources.CatalogVersion) == 0
    end

    test "by nobody, or by a person of no organization, writes nothing", ctx do
      for actor <- [nil, stranger()], {resource, action, input} <- creates() do
        for organization <- [ctx.ours.tenant | shareable(resource)] do
          assert {:error, %Ash.Error.Forbidden{}} =
                   create(resource, action, Map.put(input, :organization_id, organization),
                     actor: actor
                   )
        end
      end
    end

    test "no person writes a waiver or an approval's record, even for their own organization",
         ctx do
      opts = [actor: ctx.ours.admin, tenant: ctx.ours.tenant]

      waiver = %{
        organization_id: ctx.ours.tenant,
        kind: :waive,
        rule_id: "rule",
        reason: "a test",
        requested_by: "one person",
        approver: "another person",
        compensating_controls: ["a second look"],
        approved_at: DateTime.utc_now(),
        starts_at: DateTime.utc_now(),
        expires_at: DateTime.add(DateTime.utc_now(), 1, :day)
      }

      approval = %{
        organization_id: ctx.ours.tenant,
        process_key: "process",
        subject_id: "subject",
        requester_id: "one person",
        approver_id: "another person"
      }

      for {resource, action, input} <- [
            {Resources.PolicyOverride, :create, waiver},
            {Resources.ApprovalAttempt, :record, approval}
          ] do
        assert {:error, %Ash.Error.Forbidden{}} = create(resource, action, input, opts)
      end

      # The same waiver from the machinery is accepted: the refusal is about who asked.
      assert {:ok, _row} = create(Resources.PolicyOverride, :create, waiver, authorize?: false)
    end
  end

  defp creates do
    n = System.unique_integer([:positive])

    [
      {Resources.Catalog, :create, %{name: "catalog #{n}"}},
      {Resources.Profile, :create, %{name: "profile #{n}"}},
      {Resources.RuleSetRevision, :draft, rule_set(n)},
      {Resources.ComplianceEvaluation, :record,
       %{
         bundle_hash: "h#{n}",
         evaluator: "test",
         outcome: :compliant,
         fact_snapshot_hash: "f#{n}",
         evaluated_at: DateTime.utc_now()
       }}
    ]
  end

  # `[nil]` for a resource whose rows may belong to no organization.
  defp shareable(resource) do
    if Ash.Resource.Info.attribute(resource, :organization_id).allow_nil?, do: [nil], else: []
  end

  defp create(resource, action, input, opts) do
    Ash.create(resource, input, Keyword.put(opts, :action, action))
  end

  defp change(row, action, opts) do
    Ash.update(row, %{}, Keyword.put(opts, :action, action))
  end

  defp unchanged?(row), do: get(row, authorize?: false).status == row.status
  defp count(resource), do: Ash.count!(resource, authorize?: false)

  defp get(row, opts) do
    Ash.get!(row.__struct__, row.id, opts ++ [not_found_error?: false])
  end

  defp listed(ui, %{admin: admin, tenant: tenant}) do
    %{"updateDataModel" => %{"value" => %{"records" => records}}} =
      AshA2ui.Info.build_data_model(ui, actor: admin, tenant: tenant)

    Enum.map(records, & &1["id"])
  end
end
