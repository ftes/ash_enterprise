defmodule AshEnterprise.Journeys.ApprovedManifestsTest do
  @moduledoc """
  Every approved journey run under `priv/journeys/` still reads with the pinned
  `ash_journeys`, byte for byte: its manifest decodes, encodes back to the same bytes,
  hashes to the lock's `manifest_sha256`, and the run still proves its journey at the
  declaration hash the lock approved. The lock keeps format 2.

  A manifest format change that moved any of these would change what was approved.
  """

  use ExUnit.Case, async: true

  alias AshJourneys.{Lock, Manifest}

  @root Application.app_dir(:ash_enterprise)

  test "the lock keeps format 2 and names approved runs" do
    assert {:ok, %Lock{format: 2, journeys: journeys}} = Lock.read(@root)
    assert map_size(journeys) > 0
  end

  test "every approved manifest decodes, re-encodes to its bytes and keeps its sha256" do
    {:ok, lock} = Lock.read(@root)
    {:ok, declared} = Lock.declared()

    for {id, locales} <- lock.journeys, {locale, entry} <- locales do
      path = Path.join(Lock.approved_dir(@root, locale, id), Manifest.file_name())
      bytes = File.read!(path)
      where = "#{id} (#{locale})"

      assert sha256(bytes) == entry.manifest_sha256, "#{where}: the manifest's sha256 moved"
      assert {:ok, manifest} = Manifest.decode(bytes), "#{where}: the manifest does not read"
      assert Manifest.encode(manifest) == bytes, "#{where}: the manifest re-encodes differently"

      # A run approved from CI ran on a known, clean tree at its own commit, and
      # against no deployment.
      assert %{clean: true, commit: commit} = manifest.tree
      assert commit == manifest.commit
      assert manifest.stack == nil

      assert %{^id => journey} = declared
      assert journey.hash == entry.hash, "#{where}: the declaration hash moved"
      assert {:ok, _entry, _manifest} = Lock.verify(@root, lock, id, journey, locale)
    end
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
end
