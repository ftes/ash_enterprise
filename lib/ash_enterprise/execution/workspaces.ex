defmodule AshEnterprise.Execution.Workspaces do
  @moduledoc """
  Makes and removes the git checkout a coder run works in (ADR 0056, "A workspace is a row"),
  and records it as the run's `AshEnterprise.Execution.Workspace`.

  `provision/2` clones `:source`, a local git repository, into `<root>/<run id>` on a new
  branch `run/<run id>`, and states the commit it was cut from as the workspace's `base`
  (`AshEnterprise.Execution.WorkspaceDiff` reads the run's change against it). The row goes
  `creating`, then `ready`; a clone that fails leaves it `failed` with the reason, and no
  directory behind. Nothing is cloned from, or written to, anywhere but those two places.

  `root` and `source` are the caller's: `config :ash_enterprise, :workspaces` holds
  `root:` and `source:` for the host's own use, and tests pass their own.

  `tear_down/2` removes the directory (only one inside `root`) and records the row as torn
  down.
  """

  alias AshEnterprise.Execution
  alias AshEnterprise.Platform.SystemActor

  @timeout 120_000

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Audit.Export).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @type option :: {:source, Path.t()} | {:root, Path.t()} | {:base, String.t()}

  @doc "The configured `root` and `source`, for a caller that has no better."
  @spec config() :: keyword()
  def config, do: Application.get_env(:ash_enterprise, :workspaces, [])

  @doc """
  Provisions a workspace for `run`. Options: `:source` and `:root` (required, or from
  `config/0`) and `:base`, a ref of the source (default `"HEAD"`).
  """
  # The path is `<root>/<run id>`: the caller's root and a run's uuid.
  @sobelow_skip ["Traversal.FileModule"]
  @spec provision(map(), [option()]) :: {:ok, struct()} | {:error, term()}
  def provision(run, opts) do
    opts = Keyword.merge(config(), opts)

    with {:ok, source} <- fetch(opts, :source),
         {:ok, root} <- fetch(opts, :root),
         source = Path.expand(source),
         {:ok, base} <- resolve(source, Keyword.get(opts, :base, "HEAD")) do
      path = Path.join(Path.expand(root), run.id)
      machinery = [actor: SystemActor.oban(), tenant: run.organization_id]
      lease = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

      attrs = %{run_id: run.id, path: path, base: base, branch: "run/" <> run.id, lease: lease}
      workspace = Execution.provision_workspace!(attrs, machinery)

      case clone(source, path, base, run.id) do
        :ok ->
          Execution.mark_workspace_ready(workspace, %{}, machinery)

        {:error, reason} ->
          File.rm_rf(path)
          Execution.mark_workspace_failed(workspace, %{failure: inspect(reason)}, machinery)
          {:error, reason}
      end
    end
  end

  @doc "Removes `workspace`'s directory and records it as torn down."
  # Removed only after `inside/2` has shown the path is under the caller's root.
  @sobelow_skip ["Traversal.FileModule"]
  @spec tear_down(struct(), keyword()) :: {:ok, struct()} | {:error, term()}
  def tear_down(workspace, opts) do
    opts = Keyword.merge(config(), opts)

    with {:ok, root} <- fetch(opts, :root),
         :ok <- inside(Path.expand(root), workspace.path) do
      File.rm_rf(workspace.path)

      Execution.tear_down_workspace(workspace, %{},
        actor: SystemActor.oban(),
        tenant: workspace.organization_id
      )
    end
  end

  defp fetch(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _none -> {:error, {:missing_option, key}}
    end
  end

  defp inside(root, path) when is_binary(path) do
    if String.starts_with?(Path.expand(path), root <> "/"),
      do: :ok,
      else: {:error, :outside_root}
  end

  defp inside(_root, _path), do: {:error, :outside_root}

  defp resolve(source, ref) do
    with {:ok, sha} <- git(source, ["rev-parse", "--verify", ref <> "^{commit}"]),
         do: {:ok, String.trim(sha)}
  end

  defp clone(source, path, base, run_id) do
    with :ok <- ok(git(File.cwd!(), ["clone", "--quiet", "--no-hardlinks", source, path])) do
      ok(git(path, ["checkout", "--quiet", "-b", "run/" <> run_id, base]))
    end
  end

  defp ok({:ok, _out}), do: :ok
  defp ok(error), do: error

  defp git(dir, args) do
    task =
      Task.async(fn -> System.cmd("git", ["-C", dir | args], stderr_to_stdout: true) end)

    case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, 0}} -> {:ok, out}
      {:ok, {out, _status}} -> {:error, {:git_failed, String.slice(out, 0, 300)}}
      _timed_out -> {:error, :git_timed_out}
    end
  end
end
