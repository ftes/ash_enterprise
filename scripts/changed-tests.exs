# The test files a change affects, for `mix test.changed` (and so `mix precommit`).
#
#   elixir scripts/changed-tests.exs     # one test file per line on stdout, notes on stderr
#
# The whole suite is CI's job: it runs sharded over 26 runners, and run whole on
# one machine it holds the host for hours (see the ship-a-change skill). Locally
# you run the test files you added or affected. This picks them, so an agent
# that finishes with `mix precommit` runs those and not the suite.
#
# What counts as changed: everything that differs from the merge base with
# origin/main, committed or not, plus untracked files. Then, per changed file:
#
#   - a test file (test/**/*_test.exs): itself;
#   - a lib file: its conventional counterpart (lib/a/b.ex -> test/a/b_test.exs),
#     and every test file that mentions a module the file defines (a whole-word
#     match on the full module name);
#   - anything else (config, migrations, mix.exs, test/support, assets): not
#     mapped. It is named on stderr, and CI decides.
#
# This is a heuristic and misses what it cannot see: a test that reaches the
# module through an alias (`alias A.B` then `B.f()`), through config, or
# through data. The safety net is CI, which runs everything; this is the local
# loop. A module mentioned by more than @wide test files (a Repo, a base
# resource) is not expanded: it would select half the suite, which is the thing
# this avoids. It is named on stderr instead.
defmodule ChangedTests do
  @wide 25

  def main(_args) do
    all = test_files()
    contents = Map.new(all, &{&1, File.read!(&1)})
    read = fn path -> File.read(path) end

    {files, notes} = select(changed_paths(), all, contents, read)
    Enum.each(notes, &IO.puts(:stderr, "test.changed: " <> &1))
    Enum.each(files, &IO.puts/1)
  end

  @doc """
  `changed`: paths from git. `all`: every test file. `contents`: path => source of
  each test file. `read`: reads a changed lib file (`{:ok, src}` or `{:error, _}`,
  as a deleted file would give). Returns `{test_files, notes}`.
  """
  def select(changed, all, contents, read) do
    eligible = Enum.reject(all, &browser_test?/1)
    all_set = MapSet.new(eligible)
    contents = Map.take(contents, eligible)

    {tests, lib, other} =
      Enum.reduce(changed, {[], [], []}, fn path, {t, l, o} ->
        cond do
          browser_test?(path) ->
            {t, l, o}

          MapSet.member?(all_set, path) ->
            {[path | t], l, o}

          String.starts_with?(path, "lib/") and String.ends_with?(path, ".ex") ->
            {t, [path | l], o}

          true ->
            {t, l, [path | o]}
        end
      end)

    {from_lib, notes} =
      Enum.reduce(Enum.sort(lib), {[], []}, fn path, {found, notes} ->
        case read.(path) do
          {:ok, src} ->
            {mapped, wide} = map_lib(path, src, all_set, contents)
            {mapped ++ found, notes ++ Enum.map(wide, &wide_note/1)}

          {:error, _} ->
            {found, notes}
        end
      end)

    files = (tests ++ from_lib) |> Enum.uniq() |> Enum.sort()

    unmapped =
      case Enum.sort(other) do
        [] ->
          []

        paths ->
          [
            "no test mapping for #{Enum.join(Enum.take(paths, 4), ", ")}#{more(paths, 4)}; CI decides"
          ]
      end

    {files, notes ++ unmapped}
  end

  defp browser_test?(path), do: String.starts_with?(path, ["test/e2e/", "test/playwright/"])

  defp map_lib(path, src, all_set, contents) do
    counterpart =
      ("test/" <> String.replace_prefix(path, "lib/", ""))
      |> String.replace_suffix(".ex", "_test.exs")

    base = if MapSet.member?(all_set, counterpart), do: [counterpart], else: []

    modules =
      ~r/^\s*defmodule\s+([A-Z][\w.]*)/m |> Regex.scan(src) |> Enum.map(&List.last/1)

    Enum.reduce(modules, {base, []}, fn mod, {acc, wide} ->
      pattern = Regex.compile!("(?<![\\w.])" <> Regex.escape(mod) <> "(?![\\w])")
      hits = for {file, text} <- contents, Regex.match?(pattern, text), do: file

      if length(hits) > @wide, do: {acc, [{mod, length(hits)} | wide]}, else: {hits ++ acc, wide}
    end)
  end

  defp wide_note({mod, n}),
    do: "#{mod} is mentioned by #{n} test files (more than #{@wide}); not expanded, CI runs them"

  defp more(list, n), do: if(length(list) > n, do: " and #{length(list) - n} more", else: "")

  defp test_files, do: "test/**/*_test.exs" |> Path.wildcard() |> Enum.sort()

  defp changed_paths do
    base = merge_base()
    {diff, _} = System.cmd("git", ["diff", "--name-only", "--diff-filter=ACMR", base])
    {untracked, _} = System.cmd("git", ["ls-files", "--others", "--exclude-standard"])

    (String.split(diff, "\n", trim: true) ++ String.split(untracked, "\n", trim: true))
    |> Enum.uniq()
  end

  # origin/main, then main; without either (a lone clone, a shallow one) only
  # what differs from HEAD counts.
  defp merge_base do
    Enum.find_value(["origin/main", "main"], "HEAD", fn ref ->
      case System.cmd("git", ["merge-base", "HEAD", ref], stderr_to_stdout: true) do
        {sha, 0} -> String.trim(sha)
        _ -> nil
      end
    end)
  end
end

# Loaded without running by the test that covers `select/4`.
if System.get_env("CHANGED_TESTS_LIB") == nil, do: ChangedTests.main(System.argv())
