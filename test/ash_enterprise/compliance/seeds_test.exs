defmodule AshEnterprise.Compliance.SeedsTest do
  @moduledoc """
  The compliance seeds write their rows with no person behind them, write them once, and say
  so when they cannot write one.
  """

  use AshEnterprise.DataCase, async: false

  alias AshCompliance.Resources.{
    Catalog,
    CatalogVersion,
    Control,
    ControlMapping,
    ControlRevision,
    PolicyBundle,
    PolicyOverride,
    Profile,
    ProfileRevision,
    RuleSetRevision,
    TenantPolicySet
  }

  alias AshEnterprise.Compliance.Seeds
  alias AshEnterprise.Mdm.QualityReview
  alias AshEnterprise.Repo

  require Ash.Query

  setup do
    %{org: AshEnterprise.Platform.Seeder.seed_tenant([]).organization.id}
  end

  @seeded [
    Catalog,
    CatalogVersion,
    Control,
    ControlMapping,
    ControlRevision,
    PolicyBundle,
    PolicyOverride,
    Profile,
    ProfileRevision,
    RuleSetRevision,
    TenantPolicySet
  ]

  defp ids do
    Map.new(@seeded, fn resource ->
      {resource, resource |> Ash.read!(authorize?: false) |> Enum.map(& &1.id) |> Enum.sort()}
    end)
  end

  test "a second seed writes no second row", %{org: org} do
    {:ok, bundle} = Seeds.seed(org)
    :ok = QualityReview.seed_quality_catalog(org)

    first = ids()
    for {resource, rows} <- first, do: assert(rows != [], "#{inspect(resource)} has no row")

    assert {:ok, %{id: again}} = Seeds.seed(org)
    :ok = QualityReview.seed_quality_catalog(org)

    assert again == bundle.id
    assert ids() == first
  end

  test "the seeded rule sets leave no rule to their order", %{org: org} do
    {:ok, bundle} = Seeds.seed(org)

    assert AshCompliance.Compiler.warnings(organization_id: org) == {:ok, []}
    assert Ash.load!(bundle, :warnings, authorize?: false).warnings == []

    # The seeded draft, revision 2 of "kyc-baseline", as a trial would compile it: it takes
    # the place of revision 1.
    draft =
      RuleSetRevision
      |> Ash.Query.filter(organization_id == ^org and status == :draft)
      |> Ash.read_one!(authorize?: false)

    assert %{name: "kyc-baseline", revision: "2"} = draft
    assert AshCompliance.Compiler.warnings(organization_id: org, candidate: draft) == {:ok, []}
  end

  # A database that refuses the row stands for whatever refuses it. "Seeded before" is the
  # one reason to write nothing, and the seed looks for the row instead of guessing.
  for {what, table} <- [
        {"catalog version", "ash_compliance_catalog_versions"},
        {"control", "ash_compliance_controls"},
        {"control's revision", "ash_compliance_control_revisions"},
        {"control's mapping", "ash_compliance_control_mappings"}
      ] do
    test "a #{what} that cannot be written stops the seed", %{org: org} do
      refuse(unquote(table))
      assert_raise Ash.Error.Unknown, fn -> Seeds.seed(org) end
    end
  end

  for {what, table} <- [
        {"control", "ash_compliance_controls"},
        {"control's revision", "ash_compliance_control_revisions"}
      ] do
    test "a quality #{what} that cannot be written stops that seed", %{org: org} do
      refuse(unquote(table))
      assert_raise Ash.Error.Unknown, fn -> QualityReview.seed_quality_catalog(org) end
    end
  end

  defp refuse(table) do
    Repo.query!("ALTER TABLE #{table} ADD CONSTRAINT refused CHECK (false) NOT VALID")
  end
end
