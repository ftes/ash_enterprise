defmodule Battery.Integration.PlanningGoldenDigestTest do
  @moduledoc """
  Scenario: planning: one envelope, one digest, whichever host seals it.

  A plan pins the digest of its snapshot and a later apply is held to it, so the
  digest of one envelope must not depend on which package, host or loop sealed it.
  The envelope below is the cross-host golden one (synthetic values). Asserted here,
  on the versions the host's lock pins:

    * it seals to the golden digest through `AshPlanning.Snapshot.seal/1`, the call
      the package loop and both hosts make;
    * it is the same envelope, field for field, as the package's own golden fixture,
      and the digest literal is the one the package's and the host's tests hold;
    * stored the way a run stores it (the encoded envelope inside the problem payload,
      as JSON text) and read back, it keeps the digest, and one changed byte is
      refused;
    * any one change to the envelope moves the digest, so two plans never alias.

  The clinic's suite reproduces the same literal (`golden_digest_test.exs` there);
  the battery does not read another repository.
  """

  use ExUnit.Case, async: true

  alias AshOpenLineage.Snapshot
  alias AshOpenLineage.Snapshot.{Definition, Input}
  alias AshPlanning.Snapshot, as: PlanSnapshot

  @golden_digest "2be6f74cd9c618c1c0d0513b1acada801eda16113e21e6f33b86d542b73c036d"

  @package_fixture Path.join(Mix.Project.deps_paths()[:ash_planning], "test/support/golden.ex")
  @package_test Path.join(
                  Mix.Project.deps_paths()[:ash_planning],
                  "test/ash_planning/golden_digest_test.exs"
                )
  @host_test Path.expand("../../../test/ash_enterprise/planning/golden_digest_test.exs", __DIR__)

  defp golden do
    {:ok, eff, _} = DateTime.from_iso8601("2026-11-05T08:30:00.123456Z")
    {:ok, cut, _} = DateTime.from_iso8601("2026-11-04T22:00:00.000000Z")

    %Snapshot{
      id: "019a2c7e-4b1d-7c2e-9f3a-5d6e7f8a9b0c",
      purpose: :"planning.personal_week",
      effective_at: eff,
      knowledge_cutoff: cut,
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

  defp literals(path) do
    ~r/\b[0-9a-f]{64}\b/ |> Regex.scan(File.read!(path)) |> List.flatten() |> Enum.uniq()
  end

  test "the golden envelope seals to the cross-host digest" do
    sealed = PlanSnapshot.seal(golden())

    assert PlanSnapshot.digest(sealed) == @golden_digest
    assert PlanSnapshot.verify(sealed)
  end

  test "it is the package's golden envelope, and every host's test holds the same digest" do
    unless Code.ensure_loaded?(AshPlanning.Test.Golden), do: Code.require_file(@package_fixture)

    assert AshPlanning.Test.Golden.golden_snapshot() == golden()
    assert AshPlanning.Test.Golden.digest() == @golden_digest

    assert literals(@package_test) == [@golden_digest]
    assert literals(@host_test) == [@golden_digest]
  end

  test "stored in a problem payload as JSON text, it reads back with its digest verified" do
    sealed = PlanSnapshot.seal(golden())
    stored = Jason.encode!(%{"snapshot" => PlanSnapshot.encode(sealed)})

    assert {:ok, read} = stored |> Jason.decode!() |> PlanSnapshot.from_payload()
    assert PlanSnapshot.digest(read) == @golden_digest

    tampered = stored |> Jason.decode!() |> put_in(["snapshot", "payload_hash"], "ff66")
    assert {:error, :snapshot_digest_mismatch} = PlanSnapshot.from_payload(tampered)
  end

  test "any one change to the envelope moves the digest" do
    changes = [
      &%{&1 | id: "019a2c7e-4b1d-7c2e-9f3a-5d6e7f8a9b0d"},
      &%{&1 | world: :scenario},
      &%{&1 | payload_hash: "ee56"},
      &%{&1 | authority: %{&1.authority | tenant: "t-demo-02"}},
      &%{&1 | inputs: Enum.take(&1.inputs, 2)},
      &%{&1 | definitions: Enum.take(&1.definitions, 1)}
    ]

    digests =
      for change <- changes,
          do: golden() |> change.() |> PlanSnapshot.seal() |> PlanSnapshot.digest()

    assert length(Enum.uniq([@golden_digest | digests])) == length(changes) + 1
  end
end
