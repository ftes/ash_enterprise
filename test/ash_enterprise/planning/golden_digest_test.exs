defmodule AshEnterprise.Planning.GoldenDigestTest do
  @moduledoc """
  The cross-host golden snapshot digest, reproduced in the host.

  The planning host seals every snapshot through `AshPlanning.Loop`, which calls
  `AshPlanning.Snapshot.seal/1`. The digest is what a plan pins and what a later apply
  is held to, so the same envelope must seal to the same digest here as in the package,
  the other host and the battery (`battery/test/base_integration/planning_golden_digest_test.exs`,
  which also checks that every suite holds this literal). Synthetic values.
  """

  use ExUnit.Case, async: true

  alias AshOpenLineage.Snapshot
  alias AshOpenLineage.Snapshot.{Definition, Input}
  alias AshPlanning.Snapshot, as: PlanSnapshot

  @golden_digest "2be6f74cd9c618c1c0d0513b1acada801eda16113e21e6f33b86d542b73c036d"

  defp golden do
    {:ok, effective_at, _} = DateTime.from_iso8601("2026-11-05T08:30:00.123456Z")
    {:ok, cutoff, _} = DateTime.from_iso8601("2026-11-04T22:00:00.000000Z")

    %Snapshot{
      id: "019a2c7e-4b1d-7c2e-9f3a-5d6e7f8a9b0c",
      purpose: :"planning.personal_week",
      effective_at: effective_at,
      knowledge_cutoff: cutoff,
      world: :operational,
      authority: %{tenant: "t-demo-01", actor_id: "usr-042", completeness: :full},
      inputs: [
        %Input{
          key: "task.alpha",
          role: :demand,
          status: :value,
          source: %{resource: "Task", id: "task-1", version_number: 7},
          content_hash: "aa11"
        },
        %Input{
          key: "policy.hours",
          role: :parameter,
          status: :value,
          source: %{resource: "Policy", id: "pol-9", version_number: 2},
          content_hash: "bb22"
        },
        %Input{
          key: "policy.hours",
          role: :constraint,
          status: :unresolved,
          source: nil,
          content_hash: nil
        }
      ],
      definitions: [
        %Definition{
          kind: :dmn,
          key: "canonical.planning_requirements",
          version: "1.0.0",
          content_hash: "cc33"
        },
        %Definition{kind: :mzn, key: "personal_week", version: "3", content_hash: "dd44"}
      ],
      payload_hash: "ee55"
    }
  end

  test "the golden envelope seals to the cross-host digest" do
    assert PlanSnapshot.digest(PlanSnapshot.seal(golden())) == @golden_digest
  end

  test "an envelope stored in a problem payload reads back with its digest verified" do
    payload = %{"snapshot" => PlanSnapshot.encode(PlanSnapshot.seal(golden()))}

    assert {:ok, read} = PlanSnapshot.from_payload(payload)
    assert PlanSnapshot.digest(read) == @golden_digest

    tampered = put_in(payload, ["snapshot", "payload_hash"], "ff66")
    assert {:error, :snapshot_digest_mismatch} = PlanSnapshot.from_payload(tampered)
  end
end
