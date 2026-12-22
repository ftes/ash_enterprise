defmodule Mix.Tasks.AshEnterprise.PackageRefs do
  @shortdoc "Set each docs/packages.json ref to the commit mix.lock pins"

  @moduledoc """
  Sets the `ref` of every package and fork in `docs/packages.json` to the
  commit `mix.lock` pins for it, so a pin bump cannot leave the file behind.

      mix ash_enterprise.package_refs           # rewrite the refs that moved
      mix ash_enterprise.package_refs --check   # fail if any ref is behind

  Run it in the same commit as any `mix deps.update` of a first-party package
  or fork. `test/ash_enterprise/site_data_test.exs` fails on every CI run until
  the refs match, and twice a pin bump pushed without it turned main red for
  everyone; `scripts/pre-ci` runs the check so it shows before CI does.

  Only the refs change. A new commit can also change a row's `version` or
  `stated_status`, so the task lists the rows it moved: re-read those two
  fields at the new commit. A package that appears or disappears in `mix.lock`
  needs a row added or removed by hand; the site data test names it.

  The file is rewritten line for line, so its layout and every other field
  stay exactly as they were and the diff shows only the refs that moved.
  Nothing is compiled or started.
  """

  use Mix.Task

  @requirements ["loadpaths"]

  @path "docs/packages.json"
  @lock "mix.lock"

  # The same reading of the lock as site_data_test.exs: a first-party package or
  # fork is a git dependency in one of our own repositories.
  @ours "https://github.com/lukegalea/"

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} = OptionParser.parse!(argv, strict: [check: :boolean])
    refs = @lock |> Mix.Dep.Lock.read() |> lock_refs()

    {:ok, synced, changes} = sync(File.read!(@path), refs)

    cond do
      changes == [] ->
        Mix.shell().info("#{@path}: every ref matches #{@lock}.")

      Keyword.get(opts, :check, false) ->
        Mix.shell().error("""
        #{@path} is behind #{@lock}:
        #{describe(changes)}
        Run `mix ash_enterprise.package_refs`, re-read each moved row's version and
        stated_status at the new commit, and commit the file with the pin bump.
        """)

        exit({:shutdown, 1})

      true ->
        File.write!(@path, synced)

        Mix.shell().info("""
        Rewrote #{@path}:
        #{describe(changes)}
        Re-read each moved row's version and stated_status at the new commit.
        """)
    end
  end

  @doc """
  The commit pinned for each first-party git dependency, by package name, from
  the lock map mix reads out of `mix.lock`.
  """
  @spec lock_refs(map()) :: %{String.t() => String.t()}
  def lock_refs(lock) do
    for {name, {:git, @ours <> _, sha, _opts}} <- lock, into: %{}, do: {to_string(name), sha}
  end

  @doc """
  Rewrites the refs in `text`, the contents of `docs/packages.json`, to the
  commits in `refs`.

  Returns the new text and one `{name, old_ref, new_ref}` per row that moved,
  in file order. Rows whose name `refs` does not know are left alone.
  """
  @spec sync(String.t(), %{String.t() => String.t()}) ::
          {:ok, String.t(), [{String.t(), String.t(), String.t()}]}
  def sync(text, refs) do
    data = Jason.decode!(text)

    changes =
      for section <- ["packages", "forks"],
          %{"name" => name, "ref" => ref} <- Map.get(data, section, []),
          Map.has_key?(refs, name),
          ref != refs[name],
          do: {name, ref, refs[name]}

    synced = Enum.reduce(changes, text, &replace_ref/2)

    verify!(data, Jason.decode!(synced), refs)
    {:ok, synced, changes}
  end

  # The row's "ref" is the first one after its "name", before the row closes:
  # rows hold no nested objects, so `[^{}]` cannot run into the next row.
  defp replace_ref({name, old, new}, text) do
    pattern =
      ~r/("name":\s*"#{Regex.escape(name)}"[^{}]*?"ref":\s*")#{Regex.escape(old)}"/

    if Regex.match?(pattern, text) do
      Regex.replace(pattern, text, "\\g{1}#{new}\"", global: false)
    else
      Mix.raise("#{@path}: could not find the ref line of #{name}; set it by hand.")
    end
  end

  # The rewrite must change exactly the refs it meant to and nothing else.
  defp verify!(before, after_sync, refs) do
    expected =
      Enum.reduce(["packages", "forks"], before, fn section, acc ->
        move_section(acc, section, refs)
      end)

    if after_sync != expected do
      Mix.raise("#{@path}: the rewrite changed more than the refs; set them by hand.")
    end
  end

  defp move_section(data, section, refs) when is_map_key(data, section),
    do: Map.update!(data, section, &Enum.map(&1, fn row -> moved(row, refs) end))

  defp move_section(data, _section, _refs), do: data

  defp moved(%{"name" => name, "ref" => _} = row, refs) when is_map_key(refs, name),
    do: Map.put(row, "ref", refs[name])

  defp moved(row, _refs), do: row

  defp describe(changes) do
    Enum.map_join(changes, "\n", fn {name, old, new} ->
      "  #{name}: #{String.slice(old, 0, 12)} -> #{String.slice(new, 0, 12)}"
    end)
  end
end
