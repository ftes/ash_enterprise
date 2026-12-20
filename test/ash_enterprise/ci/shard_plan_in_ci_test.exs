defmodule AshEnterprise.CI.ShardPlanInCiTest do
  @moduledoc """
  Every suite shard of a CI run plans from the same timings, and a file no shard ran turns the
  run red.

  Each shard works out the whole plan and takes its part of it, so shards that plan from
  different timings can leave a file between them, and nothing in either shard would show it.
  """

  use ExUnit.Case, async: true

  @workflow ".github/workflows/ci.yml"
  @timings "${{ needs.route.outputs.timings }}"

  setup_all do
    %{jobs: YamlElixir.read_from_file!(@workflow)["jobs"]}
  end

  defp index(steps, text), do: Enum.find_index(steps, &((&1["run"] || "") =~ text))

  defp script(args),
    do: System.cmd("elixir", ["scripts/ci-shard.exs" | args], stderr_to_stdout: true)

  test "one job fetches the timings, and the shards are handed them before they plan",
       %{jobs: jobs} do
    fetching =
      for {id, job} <- jobs,
          Enum.any?(job["steps"], &((&1["run"] || "") =~ "-n ci-timings -D \"$dir\"")),
          do: id

    assert fetching == ["route"]
    assert jobs["route"]["outputs"]["timings"] == "${{ steps.timings.outputs.timings }}"

    for id <- ["test-shards", "tests"] do
      steps = jobs[id]["steps"]
      handed = Enum.find_index(steps, &(&1["env"]["TIMINGS"] == @timings))

      assert "route" in List.wrap(jobs[id]["needs"])
      assert is_integer(handed) and handed < index(steps, "ci-shard.exs check")
    end
  end

  test "each shard hands on what it ran, and the required result needs every file in a list",
       %{jobs: jobs} do
    # Without pipefail a tee step would take tee's exit status, and a red shard would pass.
    durability = jobs["durability-shards"]["steps"]
    assert Enum.at(durability, index(durability, "| tee"))["shell"] == "bash"
    assert index(durability, "ci-shard.exs ran") > index(durability, "| tee")

    # The suite's shards run through the flaky-rerun action, which writes the log
    # itself and keeps mix test's exit status.
    suite = jobs["test-shards"]["steps"]
    rerun = Enum.find_index(suite, &((&1["uses"] || "") =~ "ci-kit/flaky-rerun@"))
    assert Enum.at(suite, rerun)["with"]["log-file"] == "${{ runner.temp }}/test.log"
    assert index(suite, "ci-shard.exs ran") > rerun

    check = Enum.find(jobs["tests"]["steps"], &((&1["run"] || "") =~ "ci-shard.exs covered"))
    assert check["run"] =~ "ci-shard.exs durability covered"
    refute check["continue-on-error"]
  end

  @tag :tmp_dir
  test "a file in no shard's list is named and fails the check", %{tmp_dir: dir} do
    [first | rest] = Path.wildcard("test/**/*_test.exs") |> Enum.sort()
    log = Path.join(dir, "test.log")
    list = Path.join(dir, "ran.txt")

    # What `mix test --trace` prints: a header for each module, then its tests.
    File.write!(log, Enum.map(rest, &"\nSome.ModuleTest [#{&1}]\n  * test it [L#3] (1.2ms)\n"))
    assert {ran, 0} = script(["ran", log])
    assert String.split(ran, "\n", trim: true) == rest

    File.write!(list, ran)
    assert {out, 1} = script(["covered", list])
    assert out =~ "1 test files were run by no shard"
    assert out =~ first

    File.write!(list, [ran, first, "\n"])
    assert {_, 0} = script(["covered", list])
  end
end
