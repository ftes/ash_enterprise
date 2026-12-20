defmodule AshEnterprise.Execution.FilePatches do
  @moduledoc """
  A run's patch set: a unified diff of its workspace, kept one sealed row per changed path
  (`AshEnterprise.Execution.FilePatch`, ADR 0082). The host's workspace layer calls `record/4`
  with the diff when the run completes.

  `split/2` reads a `git diff` as it is written (`diff --git a/x b/x`, with the `new file`,
  `deleted file`, `rename from` and `index` lines) and gives each file its change, counts and
  blob digests. A file whose diff is larger than `limit/0` bytes keeps its path, counts and blob
  digests and no patch, marked `too_large`: it is never cut short.
  """

  alias AshEnterprise.Execution

  @default_limit 262_144

  @doc "The largest patch of one file kept, in bytes. `config :ash_enterprise, :file_patch_limit`."
  @spec limit() :: pos_integer()
  def limit, do: Application.get_env(:ash_enterprise, :file_patch_limit, @default_limit)

  @doc "The changed files of `diff`, in order."
  @spec split(String.t(), pos_integer()) :: [map()]
  def split(diff, limit \\ limit()) when is_binary(diff) do
    diff
    |> String.split(~r/^(?=diff --git )/m, trim: true)
    |> Enum.filter(&String.starts_with?(&1, "diff --git "))
    |> Enum.with_index(1)
    |> Enum.map(fn {section, seq} -> file(section, seq, limit) end)
  end

  @doc """
  Records the patch set of `diff` for `run_id`, one row a file, in order. `opts` are the
  machinery's (`actor`, `tenant`). Returns the rows. A file recorded already is refused,
  so a run's set is written once.
  """
  @spec record(String.t(), String.t() | nil, String.t(), keyword()) ::
          {:ok, [struct()]} | {:error, term()}
  def record(run_id, workspace_id, diff, opts) do
    Ash.transaction(Execution.FilePatch, fn ->
      diff
      |> split()
      |> Enum.map(fn file ->
        file
        |> Map.put(:run_id, run_id)
        |> Map.put(:workspace_id, workspace_id)
        |> Execution.record_file_patch!(opts)
      end)
    end)
  rescue
    error -> {:error, error}
  end

  defp file(section, seq, limit) do
    [header | _] = String.split(section, "\n", parts: 2)
    {from, to} = paths(header)
    lines = String.split(section, "\n")
    change = change(lines)
    path = if change == :deleted, do: from, else: to
    size = byte_size(section)
    too_large? = size > limit

    {additions, deletions} = counts(lines)

    %{
      seq: seq,
      path: path,
      from_path: if(change == :renamed, do: from),
      change: change,
      additions: additions,
      deletions: deletions,
      before_digest: blob(lines, 0),
      after_digest: blob(lines, 1),
      too_large: too_large?,
      byte_size: size,
      patch: if(too_large?, do: nil, else: section)
    }
  end

  # `diff --git a/old b/new`: the two paths, which are the same unless the file moved.
  defp paths("diff --git a/" <> rest) do
    case String.split(rest, " b/", parts: 2) do
      [from, to] -> {from, to}
      [only] -> {only, only}
    end
  end

  defp change(lines) do
    cond do
      Enum.any?(lines, &String.starts_with?(&1, "new file mode")) -> :added
      Enum.any?(lines, &String.starts_with?(&1, "deleted file mode")) -> :deleted
      Enum.any?(lines, &String.starts_with?(&1, "rename from ")) -> :renamed
      true -> :modified
    end
  end

  # Only lines after the first hunk header count: the `---` and `+++` file lines do not.
  defp counts(lines) do
    lines
    |> Enum.drop_while(&(not String.starts_with?(&1, "@@")))
    |> Enum.reduce({0, 0}, fn
      "+" <> _, {a, d} -> {a + 1, d}
      "-" <> _, {a, d} -> {a, d + 1}
      _context, acc -> acc
    end)
  end

  # `index abc123..def456 100644`: the blob names before and after, nil for a mode-only change.
  defp blob(lines, side) do
    Enum.find_value(lines, fn
      "index " <> rest ->
        rest |> String.split(" ") |> hd() |> String.split("..") |> Enum.at(side)

      _other ->
        nil
    end)
  end
end
