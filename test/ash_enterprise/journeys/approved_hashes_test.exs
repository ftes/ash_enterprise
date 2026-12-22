defmodule AshEnterprise.Journeys.ApprovedHashesTest do
  @moduledoc """
  An approved journey version's declaration hash never changes. Approved runs prove
  that hash, and the guide pages, the manual and the assistant cite those runs.

  `mix ash_journeys.lock --check` compares the compiled declarations with the
  lock, but a change that alters a hash and re-approves it in the same pull
  request rewrites the lock too, and passes. So the hashes are also written out
  here, by hand, per journey and version, and the compiled declarations and the
  lock must both match them. A test that fails here means an approved version's
  declaration changed: put it back.

  A journey that should change gets a new version (the ash_journeys rule: a new
  version is new evidence). Its hash is added here when that version is first
  approved, and the hashes of its earlier versions stay, as the record of what
  their runs proved. The lock holds one approved run per journey and locale, so
  approving a new version replaces the earlier version's entry there; this file,
  the approved run manifests in git history, and the evidence recorded from them
  keep it.
  """

  use ExUnit.Case, async: true

  alias AshJourneys.Lock

  @approved %{
    # First approved in #144 (2026-11-26), en and fr. Its lock entries gave way to
    # version 2's when that was approved.
    {"revoke_a_leavers_access", 1} =>
      "c779dc4d3696347b659685c6678a60aa30062636325456583844c87b38e0240d",
    # Approved from CI run 46721651124 (2026-12-01), en and fr: the deactivate step
    # also expects the offboarding review to wait.
    {"revoke_a_leavers_access", 2} =>
      "c8320f94ba9a90495070afc0497a4ec494a8d156f2303d85e32c258ac2e30fcd",
    # First approved in #193 (2026-11-30), en and fr.
    {"create_and_rename_a_team", 1} =>
      "d6a6de9ca9bf0b2ad4a914b6cb5f038ae3b12ed30e2707699db30de7e2fea137",
    # First approved from CI run 47883855654 (2026-12-07), en and fr: the steward
    # review surface and its three row actions.
    {"decide_a_match_candidate", 1} =>
      "017e60b293807e1282487a9c656d963136fdb319dda70bd6a637b541d838911f"
  }

  setup_all do
    {:ok, declared} = Lock.declared(Application.fetch_env!(:ash_journeys, :journeys))
    {:ok, lock} = Lock.read(File.cwd!())
    %{declared: declared, lock: lock}
  end

  test "every journey version the lock approves has its hash written out here", %{lock: lock} do
    for {id, entries} <- lock.journeys, {locale, entry} <- entries do
      assert Map.has_key?(@approved, {id, entry.version}),
             "the lock approves journey #{id} version #{entry.version} in #{locale}, " <>
               "and no hash is written out here for it"
    end
  end

  test "the lock approves each journey, in every locale, at the hash written out for its version",
       %{lock: lock} do
    for {id, entries} <- lock.journeys, {locale, entry} <- entries do
      assert entry.hash == @approved[{id, entry.version}],
             "the lock approves journey #{id} version #{entry.version} in #{locale} at " <>
               "#{entry.hash}, not #{inspect(@approved[{id, entry.version}])}"
    end
  end

  test "a declared version written out here compiles to its hash", %{declared: declared} do
    for {id, %{ir: ir, hash: hash}} <- declared,
        approved = @approved[{id, ir["version"]}],
        approved != nil do
      assert hash == approved,
             "journey #{id} version #{ir["version"]} now compiles to #{hash}, not its " <>
               "approved hash #{approved}; put its declaration back, or declare a new version"
    end
  end

  test "a declared version not written out here is newer than every approved one",
       %{declared: declared} do
    for {id, %{ir: ir}} <- declared, not Map.has_key?(@approved, {id, ir["version"]}) do
      approved = for {{^id, version}, _hash} <- @approved, do: version

      assert Enum.all?(approved, &(&1 < ir["version"])),
             "journey #{id} declares version #{ir["version"]}, which no approval wrote out " <>
               "here, and is not newer than its approved versions #{inspect(approved)}"
    end
  end

  test "every journey written out here is still declared", %{declared: declared} do
    for {{id, _version}, _hash} <- @approved do
      assert Map.has_key?(declared, id), "journey #{id} was approved and is no longer declared"
    end
  end

  test "a version's hash belongs to that version alone" do
    hashes = Map.values(@approved)
    assert length(Enum.uniq(hashes)) == length(hashes)
  end
end
