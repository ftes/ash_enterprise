defmodule AshEnterprise.Execution.WorkspaceDiff do
  @moduledoc """
  The change a coder run made in its workspace: `git diff` of the checkout against the ref it
  was cut from (`Workspace.base`), as the workspace records it. The host's tool layer made the
  checkout; this only reads it.

  It answers `{:ok, diff}` or an error that says which input failed, so a caller never takes
  nothing for "no changes":

    * `:workspace_unreadable`: no path, or the path is not a directory git can open;
    * `:base_missing`: the workspace states no base, or git has no such commit;
    * `:diff_failed`: git ran and failed, or timed out.

  The diff is of the branch the workspace names (`branch...`), or `HEAD` when it names none,
  against its base. Binary files appear as git writes them; a rename as a rename.
  """

  @timeout 30_000

  @type reason :: :workspace_unreadable | :base_missing | :diff_failed

  @spec read(map()) :: {:ok, String.t()} | {:error, reason()}
  def read(workspace) do
    with {:ok, path} <- checkout(workspace),
         {:ok, base} <- base(workspace, path) do
      diff(path, base, tip(workspace))
    end
  end

  defp checkout(%{path: path}) when is_binary(path) and path != "" do
    if File.dir?(path) and match?({_out, 0}, git(path, ["rev-parse", "--git-dir"])),
      do: {:ok, path},
      else: {:error, :workspace_unreadable}
  end

  defp checkout(_workspace), do: {:error, :workspace_unreadable}

  defp base(%{base: base}, path) when is_binary(base) and base != "" do
    case git(path, ["rev-parse", "--verify", "--quiet", base <> "^{commit}"]) do
      {_out, 0} -> {:ok, base}
      _missing -> {:error, :base_missing}
    end
  end

  defp base(_workspace, _path), do: {:error, :base_missing}

  defp tip(%{branch: branch}) when is_binary(branch) and branch != "", do: branch
  defp tip(_workspace), do: "HEAD"

  defp diff(path, base, tip) do
    args = ["diff", "--no-color", "--no-ext-diff", "--find-renames", base <> "..." <> tip, "--"]

    case git(path, args) do
      {out, 0} -> {:ok, out}
      _failed -> {:error, :diff_failed}
    end
  end

  defp git(path, args) do
    task = Task.async(fn -> System.cmd("git", ["-C", path | args], stderr_to_stdout: true) end)

    case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _timed_out_or_crashed -> {"", 1}
    end
  rescue
    _no_git -> {"", 1}
  end
end
