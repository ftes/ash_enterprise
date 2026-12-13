defmodule AshEnterpriseWeb.ComplianceTenancyTest do
  @moduledoc """
  A tenant's administrator reads that tenant's compliance rows and the shared ones, and no
  other tenant's, on every compliance surface and by id.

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
          compiler_version: "1"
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
    %{name: "rules #{n}", layer: :tenant_addition, rules_json: "{}", content_hash: "h#{n}"}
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

  defp get(row, opts) do
    Ash.get!(row.__struct__, row.id, opts ++ [not_found_error?: false])
  end

  defp listed(ui, %{admin: admin, tenant: tenant}) do
    %{"updateDataModel" => %{"value" => %{"records" => records}}} =
      AshA2ui.Info.build_data_model(ui, actor: admin, tenant: tenant)

    Enum.map(records, & &1["id"])
  end
end
