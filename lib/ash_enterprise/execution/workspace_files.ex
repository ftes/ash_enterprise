defmodule AshEnterprise.Execution.WorkspaceFiles do
  @moduledoc """
  What a coder run may do to the files of its workspace, and nothing else: list, read and edit,
  each on a path relative to the checkout (ADR 0056, "A workspace is a row").

  A path is refused when it is absolute, leaves the checkout (`..`), enters `.git`, or passes
  through a symbolic link, so a link a run (or a repository) holds cannot reach outside.
  A file over `max_bytes/0` is not read or edited. Every answer says what happened:
  `{:ok, result}` or `{:error, reason}`, where `reason` is one of `:bad_path`, `:not_found`,
  `:too_large`, `:not_text`, `:exists`, `:no_match`, `:ambiguous` or `{:io, posix}`.

  `edit/3` replaces exactly one occurrence of `old` with `new`; with an empty `old` it creates
  a file that does not exist. The caller passes the digests (`ToolJournal`'s keyed digest of a
  file's content); this module only reads and writes bytes and returns the contents before
  and after, so the caller can digest them.
  """

  @max_bytes 1_048_576

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Audit.Export).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @doc "The largest file read or edited, in bytes."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc "The absolute path of `rel` inside `root`, or `{:error, :bad_path}`."
  @spec resolve(Path.t(), term()) :: {:ok, Path.t()} | {:error, :bad_path}
  def resolve(root, rel) when is_binary(rel) and rel != "" do
    parts = Path.split(rel)

    if Path.type(rel) == :relative and ".." not in parts and ".git" not in parts and
         not String.contains?(rel, <<0>>) and not link_on_path?(root, parts) do
      {:ok, Path.join(root, rel)}
    else
      {:error, :bad_path}
    end
  end

  def resolve(_root, _rel), do: {:error, :bad_path}

  @doc "The files under `rel` (default the whole checkout), relative, sorted, without `.git`."
  @spec list(Path.t(), term()) :: {:ok, [String.t()]} | {:error, term()}
  def list(root, rel) do
    with {:ok, dir} <- directory(root, rel) do
      files =
        dir
        |> Path.join("**")
        |> Path.wildcard(match_dot: true)
        |> Enum.reject(&(File.dir?(&1) or git?(root, &1) or link?(&1)))
        |> Enum.map(&Path.relative_to(&1, root))
        |> Enum.sort()

      {:ok, files}
    end
  end

  @doc "The text of the file at `rel`."
  @spec read(Path.t(), term()) :: {:ok, String.t()} | {:error, term()}
  def read(root, rel) do
    with {:ok, path} <- resolve(root, rel),
         {:ok, content} <- slurp(path) do
      text(content)
    end
  end

  @doc """
  Edits the file at `rel`. Returns `{:ok, %{before: content | nil, after: content}}`; nothing
  is written unless the whole edit is valid.
  """
  @spec edit(Path.t(), term(), %{old: String.t(), new: String.t()}) ::
          {:ok, %{before: String.t() | nil, after: String.t()}} | {:error, term()}
  def edit(root, rel, %{old: "", new: new}) when is_binary(new) do
    with {:ok, path} <- resolve(root, rel),
         :ok <- absent(path),
         :ok <- write(path, new) do
      {:ok, %{before: nil, after: new}}
    end
  end

  def edit(root, rel, %{old: old, new: new}) when is_binary(old) and is_binary(new) do
    with {:ok, path} <- resolve(root, rel),
         {:ok, content} <- slurp(path),
         {:ok, before} <- text(content),
         {:ok, changed} <- replace_once(before, old, new),
         :ok <- write(path, changed) do
      {:ok, %{before: before, after: changed}}
    end
  end

  defp absent(path), do: if(File.exists?(path), do: {:error, :exists}, else: :ok)

  defp replace_once(content, old, new) do
    case :binary.matches(content, old) do
      [] ->
        {:error, :no_match}

      [{at, len}] ->
        {:ok,
         binary_part(content, 0, at) <>
           new <> binary_part(content, at + len, byte_size(content) - at - len)}

      _many ->
        {:error, :ambiguous}
    end
  end

  defp directory(root, nil), do: {:ok, root}
  defp directory(root, ""), do: {:ok, root}

  defp directory(root, rel) do
    with {:ok, path} <- resolve(root, rel) do
      if File.dir?(path), do: {:ok, path}, else: {:error, :not_found}
    end
  end

  defp slurp(path) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} when size > @max_bytes -> {:error, :too_large}
      {:ok, %{type: :regular}} -> read_all(path)
      {:ok, _other} -> {:error, :bad_path}
      {:error, :enoent} -> {:error, :not_found}
      {:error, posix} -> {:error, {:io, posix}}
    end
  end

  # The path is `resolve/2`'s: relative, no `..`, no `.git`, no link on the way, under the
  # workspace's own root.
  @sobelow_skip ["Traversal.FileModule"]
  defp read_all(path) do
    case File.read(path) do
      {:ok, content} -> {:ok, content}
      {:error, posix} -> {:error, {:io, posix}}
    end
  end

  defp text(content) do
    if String.valid?(content), do: {:ok, content}, else: {:error, :not_text}
  end

  # As `read_all/1`: only a path `resolve/2` returned.
  @sobelow_skip ["Traversal.FileModule"]
  defp write(path, content) do
    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path, content) do
      :ok
    else
      {:error, posix} -> {:error, {:io, posix}}
    end
  end

  defp link_on_path?(root, parts) do
    parts
    |> Enum.scan(root, &Path.join(&2, &1))
    |> Enum.any?(&link?/1)
  end

  defp link?(path), do: match?({:ok, %{type: :symlink}}, File.lstat(path))

  defp git?(root, path), do: Path.relative_to(path, root) |> Path.split() |> hd() == ".git"
end
