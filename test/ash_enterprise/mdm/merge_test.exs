defmodule AshEnterprise.Mdm.MergeTest do
  @moduledoc """
  MDM-5: the merge write — survivorship picks per-attribute winners, the
  loser survives pointing at the survivor, SourceIdentity periods repoint,
  and the whole thing audits under ONE correlation id. The unmerge
  correction restores the loser.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Mdm.TestSupport

  alias AshEnterprise.Mdm.{MatchRuleSet, SourceIdentity}
  alias AshEnterprise.Platform.Seeder

  setup do
    %{organization: org, user: admin} =
      Seeder.seed_tenant(
        name: "Mdm Merge #{System.unique_integer([:positive])}",
        unique_name: "mdm-merge-#{System.unique_integer([:positive])}",
        email: "admin-#{System.unique_integer([:positive])}@example.test"
      )

    Seeder.seed_platform_organization()

    %{org: org.id, admin: admin}
  end

  defp golden!(org, admin, name, email) do
    AshEnterprise.Canonical.Person
    |> Ash.Changeset.for_create(:upsert_from_source, %{
      name: name,
      email: email,
      owner_id: admin.id,
      owning_business_unit_id: admin.owning_business_unit_id
    })
    |> Ash.create!(tenant: org, authorize?: false)
  end

  defp identity!(org, external_id, golden) do
    SourceIdentity
    |> Ash.Changeset.for_create(:open, %{
      source: :manual_csv,
      stream: :upload,
      external_id: external_id,
      golden_resource: "AshEnterprise.Canonical.Person",
      golden_id: golden.id,
      asserted_by: :mapping
    })
    |> Ash.create!(tenant: org, authorize?: false)
  end

  test "merge: survivorship fills nils, loser points at survivor, XREF repoints", %{
    org: org,
    admin: admin
  } do
    survivor = golden!(org, admin, "Ann Existing", nil)
    loser = golden!(org, admin, nil, "ann@x.io")

    ident = identity!(org, "ext-1", loser)

    loser
    |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: survivor.id},
      tenant: org,
      authorize?: false
    )
    |> Ash.update!(tenant: org, authorize?: false)

    reloaded_loser = Ash.reload!(loser, tenant: org, authorize?: false)
    reloaded_survivor = Ash.reload!(survivor, tenant: org, authorize?: false)

    # Non-destructive by construction: the loser's row survives, pointing.
    assert reloaded_loser.merged == true
    assert reloaded_loser.master_id == survivor.id

    # Survivorship non_null: the survivor gained the email it lacked.
    assert to_string(reloaded_survivor.email) == "ann@x.io"
    assert reloaded_survivor.merged == false

    # The XREF repointed at the survivor: one current identity, new golden.
    {:ok, current} =
      SourceIdentity.current_for(ident.source, ident.stream, ident.external_id,
        tenant: org,
        authorize?: false
      )

    assert current
    assert current.golden_id == survivor.id
  end

  test "unmerge: the loser stands alone again", %{org: org, admin: admin} do
    survivor = golden!(org, admin, "Ann Existing", "ann@x.io")
    loser = golden!(org, admin, "Ann Duplicate", "ann2@x.io")

    loser =
      loser
      |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: survivor.id},
        tenant: org,
        authorize?: false
      )
      |> Ash.update!(tenant: org, authorize?: false)

    unmerged =
      loser
      |> Ash.Changeset.for_update(:mdm_unmerge, %{}, tenant: org, authorize?: false)
      |> Ash.update!(tenant: org, authorize?: false)

    result =
      AshEnterprise.Repo.query!("SELECT merged FROM canonical_people WHERE id = $1::uuid", [
        Ecto.UUID.dump!(unmerged.id)
      ])

    assert result.rows == [[false]],
           "DB merged=#{inspect(result.rows)}; returned merged=#{unmerged.merged}"

    reloaded = Ash.reload!(unmerged, tenant: org, authorize?: false)
    assert reloaded.merged == false
    # Stale provenance must not survive: a later merge→unmerge cycle would
    # restore from data the merge retracted.
    assert is_nil(reloaded.merge_provenance)
    assert reloaded.master_id == nil
    assert to_string(reloaded.email) == "ann2@x.io"
    assert reloaded.master_id == nil
    assert reloaded.name == "Ann Duplicate"
  end

  test "unmerge: an address the survivor took goes back to the loser", %{org: org, admin: admin} do
    survivor = golden!(org, admin, "Ann Existing", nil)
    loser = golden!(org, admin, nil, "ann@x.io")

    loser =
      loser
      |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: survivor.id},
        tenant: org,
        authorize?: false
      )
      |> Ash.update!(tenant: org, authorize?: false)

    assert to_string(Ash.reload!(survivor, tenant: org, authorize?: false).email) == "ann@x.io"

    unmerged =
      loser
      |> Ash.Changeset.for_update(:mdm_unmerge, %{}, tenant: org, authorize?: false)
      |> Ash.update!(tenant: org, authorize?: false)

    assert to_string(unmerged.email) == "ann@x.io"
    assert is_nil(Ash.reload!(survivor, tenant: org, authorize?: false).email)
    assert Ash.reload!(survivor, tenant: org, authorize?: false).name == "Ann Existing"
  end

  describe "the merge records who won" do
    @rules [%{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}]
    @survivorship %{
      "default" => "non_null",
      "attributes" => %{"email" => %{"strategy" => "most_complete"}}
    }

    test "per-field winner and strategy, with the deciding rule set", %{org: org, admin: admin} do
      rule_set = active_rule_set!(org, @survivorship)
      survivor = golden!(org, admin, "Ann Existing", nil)
      loser = golden!(org, admin, "Ann Other", "ann@x.io")

      provenance =
        survivor.id |> merge!(loser, org) |> Ash.reload!(tenant: org, authorize?: false)

      provenance = provenance.merge_provenance

      assert %{"winner" => "survivor", "strategy" => "non_null", "source" => "pre_assertion"} =
               provenance["winners"]["name"]

      assert %{"winner" => "loser", "strategy" => "most_complete", "assertion_id" => id} =
               provenance["winners"]["email"]

      assert is_binary(id)

      assert provenance["rule_set_id"] == rule_set.id

      assert provenance["rule_set_content_hash"] ==
               AshMdm.Mapping.ContentHash.hash!(%{rules: @rules, survivorship: @survivorship})

      # The unmerge's keys are still there, in their place.
      assert provenance["survivor_id"] == survivor.id
      assert Map.has_key?(provenance, "moved_identity_ids")
      assert Map.has_key?(provenance, "joins")
    end

    test "no rule set: the default policy decides, and no rule set is named", %{
      org: org,
      admin: admin
    } do
      survivor = golden!(org, admin, "Ann Existing", "ann@x.io")
      loser = golden!(org, admin, "Ann Other", "ann2@x.io")

      merged = survivor.id |> merge!(loser, org) |> Ash.reload!(tenant: org, authorize?: false)

      assert %{"winner" => "survivor", "strategy" => "non_null"} =
               merged.merge_provenance["winners"]["email"]

      assert merged.merge_provenance["rule_set_id"] == nil
      assert merged.merge_provenance["rule_set_content_hash"] == nil
    end

    test "a field neither record has is recorded with no winner", %{org: org, admin: admin} do
      survivor = golden!(org, admin, nil, "ann@x.io")
      loser = golden!(org, admin, nil, "ann2@x.io")

      merged = survivor.id |> merge!(loser, org) |> Ash.reload!(tenant: org, authorize?: false)

      assert merged.merge_provenance["winners"]["name"] == %{
               "winner" => nil,
               "strategy" => "non_null",
               "source" => nil,
               "assertion_id" => nil
             }
    end

    defp active_rule_set!(org, survivorship) do
      MatchRuleSet
      |> Ash.Changeset.for_create(
        :draft,
        %{
          golden_resource: "AshEnterprise.Canonical.Person",
          rules: @rules,
          survivorship: survivorship
        },
        tenant: org,
        authorize?: false
      )
      |> Ash.create!(tenant: org, authorize?: false)
      |> Ash.Changeset.for_update(:activate, %{}, tenant: org, authorize?: false)
      |> Ash.update!(tenant: org, authorize?: false)
    end

    defp merge(survivor_id, loser, org) do
      loser
      |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: survivor_id},
        tenant: org,
        authorize?: false
      )
      |> Ash.update(tenant: org, authorize?: false)
    end

    defp merge!(survivor_id, loser, org) do
      {:ok, merged} = merge(survivor_id, loser, org)
      merged
    end
  end

  test "a record cannot merge into itself", %{org: org, admin: admin} do
    p = golden!(org, admin, "Solo", "solo@x.io")

    assert {:error, %Ash.Error.Invalid{}} =
             p
             |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: p.id},
               tenant: org,
               authorize?: false
             )
             |> Ash.update(tenant: org, authorize?: false)
  end
end
