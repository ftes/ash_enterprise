defmodule AshEnterprise.CI.PreCiReadsTest do
  # scripts/pre-ci skips a push step locally when none of the files it reads
  # changed. The compile step's list must therefore hold every file the
  # compiler reads, not only the app's sources: an @external_resource outside
  # them (docs/controls.json, docs/ontology.json) changed alone would skip
  # compile, and the miss would first show in CI. This reads the list from
  # the compiler's own manifest, so a new @external_resource is checked the day
  # it is added.
  use ExUnit.Case, async: true

  @script "scripts/pre-ci"

  test "every tracked file the compiler reads is in the compile step's reads" do
    externals = compiler_inputs()
    assert externals != [], "the compiler manifest named no files: is the build missing?"

    tracked = git_ls_files([])
    covered = MapSet.new(git_ls_files(compile_reads()))

    missing =
      externals
      |> Enum.filter(&MapSet.member?(tracked, &1))
      |> Enum.reject(&MapSet.member?(covered, &1))

    assert missing == [],
           "scripts/pre-ci's compile reads miss files the compiler reads; add their paths to `compiled`:\n" <>
             Enum.join(missing, "\n")
  end

  # The repository files the compiler manifest names (sources and external
  # resources), relative to the project root. Walks the whole term, so it does
  # not depend on the manifest's internal shape.
  defp compiler_inputs do
    manifest = Path.join(Mix.Project.manifest_path(), "compile.elixir")
    term = manifest |> File.read!() |> :erlang.binary_to_term()

    term
    |> binaries()
    |> Enum.filter(&(Path.type(&1) == :relative and File.regular?(&1)))
    |> Enum.uniq()
  end

  defp binaries(b) when is_binary(b), do: [b]
  defp binaries(t) when is_tuple(t), do: t |> Tuple.to_list() |> binaries()
  defp binaries(l) when is_list(l), do: Enum.flat_map(l, &binaries/1)

  # A struct in the manifest (a Time a module attribute holds, say) is a value,
  # not a container of paths.
  defp binaries(%_{}), do: []

  defp binaries(m) when is_map(m),
    do: Enum.flat_map(m, fn {k, v} -> binaries(k) ++ binaries(v) end)

  defp binaries(_), do: []

  # The compile step's pathspecs, with the variables they use expanded.
  defp compile_reads do
    source = File.read!(@script)

    vars =
      for [_, name, value] <- Regex.scan(~r/^(\w+)="([^"]*)"$/m, source),
          into: %{},
          do: {name, value}

    [_, compile] = Regex.run(~r/^\s*\[compile\]="([^"]*)"$/m, source)

    compile
    |> String.replace(~r/\$(\w+)/, fn "$" <> name -> Map.fetch!(vars, name) end)
    |> String.replace(~r/\$(\w+)/, fn "$" <> name -> Map.fetch!(vars, name) end)
    |> String.split()
  end

  defp git_ls_files(pathspecs) do
    {out, 0} = System.cmd("git", ["ls-files", "--" | pathspecs])
    out |> String.split("\n", trim: true) |> MapSet.new()
  end
end
