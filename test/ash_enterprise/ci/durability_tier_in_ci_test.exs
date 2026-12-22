defmodule AshEnterprise.CI.DurabilityTierInCiTest do
  @moduledoc """
  CI runs every file of the durability tier, and a red one blocks a merge.

  The suite excludes the tier, so a tier file that no job runs looks the same as one that
  passes. `scripts/ci-shard.exs durability` finds the files by what they say, and this holds
  the workflow to it: each file is in one shard or has one job of its own, the shards' job runs
  what the script hands out, and the required result waits for it.
  """

  use ExUnit.Case, async: true

  @workflow ".github/workflows/ci.yml"

  setup_all do
    %{jobs: YamlElixir.read_from_file!(@workflow)["jobs"]}
  end

  # The files whose text names the tier, found here without the script. The brackets keep this
  # file's own text from naming it.
  defp tier_files do
    for file <- Path.wildcard("test/**/*_test.exs"),
        File.read!(file) =~ ~r/use AshEnterprise\.Durability[C]ase|tag :durabilit[y]\b/,
        do: file
  end

  defp shard_files(total) do
    for shard <- 1..total,
        file <- script!(["files", to_string(shard), to_string(total)]) |> String.split("\n"),
        file != "",
        do: file
  end

  defp script!(args) do
    {out, status} =
      System.cmd("elixir", ["scripts/ci-shard.exs", "durability" | args], stderr_to_stdout: true)

    assert status == 0, out
    out
  end

  test "every file of the tier is in one shard or has a job of its own", %{jobs: jobs} do
    total = length(jobs["durability-shards"]["strategy"]["matrix"]["partition"])
    own = jobs["durability"]["strategy"]["matrix"]["file"]
    run = own ++ shard_files(total)

    assert tier_files() -- run == []
    assert run == Enum.uniq(run)
    script!(["check", to_string(total)])
  end

  test "the shards' job runs the files the script hands it, after checking the assignment",
       %{jobs: jobs} do
    # A step's command is its `run`, or the `command` it hands flaky-rerun.
    commands =
      jobs["durability-shards"]["steps"]
      |> Enum.map(&(&1["run"] || get_in(&1, ["with", "command"])))
      |> Enum.reject(&is_nil/1)

    check = Enum.find_index(commands, &(&1 =~ "ci-shard.exs durability check"))
    files = Enum.find_index(commands, &(&1 =~ "ci-shard.exs durability files"))
    run = Enum.find_index(commands, &(&1 =~ "mix test.durability"))

    assert is_integer(check) and is_integer(files) and is_integer(run)
    assert check < files and files < run
    assert Enum.at(commands, run) =~ "steps.files.outputs.files"
  end

  test "a red durability run is rerun whole, same seed, through flaky-rerun", %{jobs: jobs} do
    for job <- ["durability", "durability-shards"] do
      step = Enum.find(jobs[job]["steps"], &(&1["name"] == "Durability tier"))

      assert step["uses"] =~ ~r"^lukegalea/ci-kit/flaky-rerun@[0-9a-f]{40}$", job
      assert step["with"]["command"] =~ "mix test.durability", job
    end
  end

  test "the required result of the suite waits for the tier's shards and fails with them",
       %{jobs: jobs} do
    required = jobs["tests"]

    assert required["name"] == "Test suite (all shards)"
    assert "durability-shards" in required["needs"]

    last = List.last(required["steps"])
    assert last["if"] == "always()"
    assert last["run"] =~ ~s(test "${{ needs.durability-shards.result }}" = success)
  end
end
