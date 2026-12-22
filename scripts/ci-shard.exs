# Time-balanced test sharding for CI.
#
#   elixir scripts/ci-shard.exs files  SHARD TOTAL   # print this shard's files, one per line
#   elixir scripts/ci-shard.exs check  TOTAL         # assert every file is in exactly one shard
#   elixir scripts/ci-shard.exs plan   TOTAL         # print each shard's predicted seconds
#   elixir scripts/ci-shard.exs timings [--blend] JSON...
#                                                    # rewrite test/support/ci_timings.json
#                                                    # from CI shards' recorded timings (see below)
#   elixir scripts/ci-shard.exs ran JSON             # print the files a shard's recorded timings say ran
#   elixir scripts/ci-shard.exs covered LIST...      # assert the `ran` lists hold every file
#
# Each of these takes a leading `durability` to mean the durability tier's shards
# (docs/DURABILITY-TESTS.md) instead of the suite's:
#
#   elixir scripts/ci-shard.exs durability files SHARD TOTAL
#   elixir scripts/ci-shard.exs durability timings JSON...  # test/support/ci_durability_timings.json
#
# The tier is read from the test files, not from a list: a file belongs to it when
# its text uses `DurabilityCase` or names the `:durability` tag. So a new file is in
# a shard as soon as it exists. The files the workflow's `durability` job names have
# a job each and are left out of the shards; `check` proves the two together hold
# every tier file once.
#
# Files are assigned longest-first to the currently lightest shard, using the
# seconds recorded in test/support/ci_timings.json. A file missing from that
# file (a new test) gets the median recorded weight, so it still lands
# somewhere sensible. battery/ is its own mix project and is not under test/.
#
# Every shard computes the whole plan and takes its part, so the parts fit only
# when the shards plan from the same seconds. CI's `route` job fetches the newest
# once and hands them to every shard; `check` proves one plan holds every file,
# and `covered` proves the shards between them ran every file.
#
# Refreshing the timings: each shard job runs `mix test` with TEST_TIMINGS_OUT set, so
# AshEnterprise.TestTimings (test/support/test_timings.ex) writes a JSON object of the seconds
# each file took: a sync module's wall clock, an async module's test time over `max_cases`
# scaled to the async phase. Every file that started is in it, so its keys are also the files
# the shard ran. `timings` keeps only files that exist in this checkout, so a renamed or
# deleted test drops out. The shards do not pass `--slowest-modules` or `--trace`: either forces
# `max_cases: 1`, which ran every async file one at a time.
#
# Every green CI run does this already: the `Test suite (all shards)` job
# blends its shards' recorded timings into the committed file (--blend), uploads it as the
# `ci-timings` artifact and says in its summary how many files the committed one is
# missing. Commit it when that number grows, or when the plan's shards drift
# apart (2026-11-26: 207 of 420 files unrecorded, shards from 17 to 55 min):
#
#   gh run download RUN -n ci-timings -D test/support
#
# A main push whose tree a pull request already tested skips its suites and
# blends nothing, so the timings CI plans from can fall days behind. To refresh
# them without a commit, run the workflow on main by hand
# (`gh workflow run ci.yml --ref main`): `route` plans from the newest green
# main run that has the artifact, pushed or started by hand.
#
# By hand, from the `ran-suite-N` artifacts of green runs (one timings.json per shard job):
#
#   gh run download RUN -p 'ran-suite-*' -D /tmp/ran
#   elixir scripts/ci-shard.exs timings /tmp/ran/ran-suite-*/timings.json
#
# Locally: TEST_TIMINGS_OUT=/tmp/t.json mix test FILES writes the same object.
#
# Files from several runs are averaged per file, and --blend averages the result
# with the committed timings. Use more than one run when you can: runner speed
# differs between jobs, so a single run's timings carry the speed of the
# runners it drew.
defmodule CiShard do
  @workflow ".github/workflows/ci.yml"
  @durability_case "test/support/durability_case.ex"

  def main(["durability" | args]), do: run(args, :durability)
  def main(args), do: run(args, :suite)

  defp run(["files", shard, total], suite) do
    {shard, total} = {String.to_integer(shard), String.to_integer(total)}

    shards(suite, total)
    |> Enum.at(shard - 1)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
    |> Enum.each(&IO.puts/1)
  end

  defp run(["check", total], suite) do
    total = String.to_integer(total)
    all = all_files(suite)
    own = own_job_files(suite)
    shards = shards(suite, total)
    assigned = own ++ (shards |> List.flatten() |> Enum.map(&elem(&1, 0)))
    empty = Enum.count(shards, &(&1 == []))
    wrappers = case_wrappers(suite)

    dupes = assigned -- Enum.uniq(assigned)
    missing = all -- assigned
    extra = assigned -- all

    if dupes == [] and missing == [] and extra == [] and length(assigned) == length(all) and
         empty == 0 and wrappers == [] do
      IO.puts(
        "ok: #{length(all)} test files, each in exactly one of #{total} shards" <>
          if(own == [], do: "", else: " or #{length(own)} jobs of their own")
      )

      case unrecorded(suite) do
        [] ->
          :ok

        files ->
          IO.puts(
            "#{length(files)} of #{length(all)} files have no recorded timing and weigh the median " <>
              "(#{round(median(suite))}s); refresh #{timings_path(suite)} (see the header of this script)"
          )
      end
    else
      IO.puts(
        :stderr,
        "shard assignment is wrong: dupes=#{inspect(dupes)} missing=#{inspect(missing)} " <>
          "extra=#{inspect(extra)} empty_shards=#{empty} " <>
          "case_templates_that_hide_the_tier=#{inspect(wrappers)}"
      )

      System.halt(1)
    end
  end

  defp run(["plan", total], suite) do
    shards(suite, String.to_integer(total))
    |> Enum.with_index(1)
    |> Enum.each(fn {fs, i} ->
      IO.puts(
        "shard #{i}: #{length(fs)} files, #{Enum.sum(Enum.map(fs, &elem(&1, 1))) |> round()}s"
      )
    end)
  end

  defp run(["ran", json], _suite) do
    json
    |> read_seconds()
    |> Map.keys()
    |> Enum.sort()
    |> Enum.each(&IO.puts/1)
  end

  defp run(["covered" | lists], suite) when lists != [] do
    ran = Enum.flat_map(lists, &(&1 |> File.read!() |> String.split("\n", trim: true)))
    expected = all_files(suite) -- own_job_files(suite)

    case expected -- ran do
      [] ->
        IO.puts(
          "ok: #{length(expected)} test files, each run by one of the #{length(lists)} shards"
        )

      missing ->
        IO.puts(:stderr, "#{length(missing)} test files were run by no shard:")
        Enum.each(missing, &IO.puts(:stderr, "  " <> &1))
        System.halt(1)
    end
  end

  defp run(["timings", "--blend" | files], suite) when files != [],
    do: write_timings(suite, files, true)

  defp run(["timings" | files], suite) when files != [], do: write_timings(suite, files, false)

  defp run(_, _),
    do:
      (
        IO.puts(:stderr, "usage: see the header of scripts/ci-shard.exs")
        System.halt(2)
      )

  # Each JSON file is one shard job's AshEnterprise.TestTimings output, whose
  # seconds already sum a file's modules; across files they are averaged, so the
  # shards of several runs give each file its mean. GitHub's runners differ in speed by up
  # to half between jobs of one run, and every file in a shard carries its
  # runner's speed, so one run's timings are biased by the runners it drew.
  # --blend also averages with the committed timings, which is how CI refreshes
  # them: each refresh moves halfway towards the latest run.
  defp write_timings(suite, files, blend?) do
    samples =
      Enum.reduce(files, %{}, fn file, acc ->
        file
        |> read_seconds()
        |> Enum.reduce(acc, fn {f, s}, a -> Map.update(a, f, [s], &[s | &1]) end)
      end)

    measured = Map.new(samples, fn {f, ss} -> {f, Enum.sum(ss) / length(ss)} end)

    timings =
      if blend?,
        do: Map.merge(recorded(suite), measured, fn _f, old, new -> (old + new) / 2 end),
        else: measured

    present = MapSet.new(all_files(suite))

    ordered =
      timings
      |> Enum.filter(fn {f, _} -> MapSet.member?(present, f) end)
      |> Enum.sort_by(fn {f, s} -> {-s, f} end)
      |> Enum.map(fn {f, s} -> {f, Float.round(s * 1.0, 1)} end)

    body = Enum.map_join(ordered, ",\n", fn {f, s} -> ~s(  #{JSON.encode!(f)}: #{s}) end)
    path = timings_path(suite)
    File.write!(path, "{\n" <> body <> "\n}\n")
    IO.puts("wrote #{length(ordered)} timings to #{path}")
  end

  defp timings_path(:suite), do: "test/support/ci_timings.json"
  defp timings_path(:durability), do: "test/support/ci_durability_timings.json"

  # test/playwright is the Playwright tier's, which runs in dev against the dev server
  # (`mix test.playwright`, the e2e job), never in a shard.
  defp test_files,
    do:
      Path.wildcard("test/**/*_test.exs")
      |> Enum.reject(&String.starts_with?(&1, "test/playwright/"))
      |> Enum.sort()

  defp all_files(:suite), do: test_files()

  # What marks a file as the durability tier's is wider than the ways it is written today: a
  # file caught by mistake costs a shard nothing, and one that is missed never runs in CI.
  defp all_files(:durability) do
    marks = ~r/DurabilityCase\b|:durability\b|\bdurability:\s*true/
    Enum.filter(all_files(:suite), &(File.read!(&1) =~ marks))
  end

  # The files the workflow gives a job each: the entries of the `durability` job's matrix.
  # Read from the workflow, so taking one out of the matrix puts it in a shard.
  defp own_job_files(:suite), do: []

  defp own_job_files(:durability) do
    case Regex.run(~r/^  durability:\n(.*?)(?=^  \S)/ms, File.read!(@workflow)) do
      [_, job] ->
        ~r/^ +- (test\/\S+_test\.exs) *$/m
        |> Regex.scan(job, capture: :all_but_first)
        |> List.flatten()

      nil ->
        []
    end
  end

  # A case template that used `DurabilityCase` itself would put the tag on files whose own
  # text never names the tier, and the files are how the tier is found.
  defp case_wrappers(:suite), do: []

  defp case_wrappers(:durability) do
    Path.wildcard("test/support/**/*.{ex,exs}")
    |> Enum.reject(&(&1 == @durability_case))
    |> Enum.filter(&(File.read!(&1) =~ ~r/use AshEnterprise\.DurabilityCase|tag :durability\b/))
  end

  defp recorded(suite) do
    path = timings_path(suite)
    if File.exists?(path), do: path |> File.read!() |> JSON.decode!(), else: %{}
  end

  defp median(suite) do
    sorted = recorded(suite) |> Map.values() |> Enum.sort()
    if sorted == [], do: 1.0, else: Enum.at(sorted, div(length(sorted), 2)) * 1.0
  end

  defp unrecorded(suite) do
    recorded = recorded(suite)
    Enum.reject(all_files(suite), &Map.has_key?(recorded, &1))
  end

  defp weights(suite) do
    {recorded, default} = {recorded(suite), median(suite)}

    for f <- all_files(suite) -- own_job_files(suite),
        do: {f, Map.get(recorded, f, default) * 1.0}
  end

  defp shards(suite, total) do
    empty = for _ <- 1..total, do: {0.0, []}

    weights(suite)
    |> Enum.sort_by(fn {f, w} -> {-w, f} end)
    |> Enum.reduce(empty, fn {f, w} = item, bins ->
      _ = f

      {{load, files}, idx} =
        bins |> Enum.with_index() |> Enum.min_by(fn {{l, _}, i} -> {l, i} end)

      List.replace_at(bins, idx, {load + w, [item | files]})
    end)
    |> Enum.map(fn {_, files} -> files end)
  end

  # A shard's AshEnterprise.TestTimings output: test file => seconds.
  defp read_seconds(path) do
    case path |> File.read!() |> JSON.decode!() do
      %{} = seconds when map_size(seconds) > 0 ->
        if Enum.all?(seconds, fn {f, s} -> is_binary(f) and is_number(s) end),
          do: seconds,
          else: raise("#{path} is not a map of test file to seconds")

      _ ->
        raise "#{path} records no test file"
    end
  end
end

CiShard.main(System.argv())
