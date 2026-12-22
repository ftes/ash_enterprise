defmodule AshEnterprise.Induction.MappingOpsFilingTest do
  @moduledoc """
  The filing half of Phase 1 (ADR 0096): the search's answer recorded on the
  mapping's proposal provenance (MDM-8) — a draft for a person, never an
  activation. Needs the sandbox and a seeded tenant, so it lives apart from
  the pure tests.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Induction.MappingOps
  alias AshEnterprise.Platform.SystemActor

  test "file_proposal/3 records the search on the mapping's proposal provenance" do
    admin = tenant!()

    mapping =
      AshEnterprise.Mdm.Mapping
      |> Ash.Changeset.for_create(:draft, %{
        direction: :ingress,
        source: "manual_csv",
        stream: "induction_test_contacts",
        target_resource: "AshEnterprise.Canonical.Person",
        field_rules: [
          %{"path" => "Email", "target" => "email", "op" => "identity", "args" => %{}}
        ],
        observed_schema: %{"Email" => %{}}
      })
      |> Ash.create!(tenant: admin.tenant, authorize?: false)

    pairs = [{"  Zoe  ", "Zoe"}, {"  Data  ", "Data"}]

    assert {:ok, proposal} =
             MappingOps.file_proposal(mapping.id, pairs,
               actor: SystemActor.proposer(),
               tenant: admin.tenant
             )

    assert proposal.stage == :deterministic_only
    assert proposal.mapping_id == mapping.id
    # "  Zoe  " is fixed by more than one closed operator (trim and
    # collapse_whitespace agree); what matters is that an exact fit is filed.
    assert [%{"exact" => true} | _] = proposal.raw["candidates"]
    assert proposal.raw["posterior"]["calibrated"] == false
  end
end
