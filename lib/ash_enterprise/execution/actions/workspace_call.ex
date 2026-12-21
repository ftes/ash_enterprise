defmodule AshEnterprise.Execution.Actions.WorkspaceCall do
  @moduledoc """
  One workspace tool call (`AshEnterprise.Execution.WorkspaceTools`): find the run it is made
  for, find that run's ready workspace, do the file work (`WorkspaceFiles`) and journal the
  call (`ToolJournal`).

  The run comes from the invocation the call runs as, checked against the rows the tenant stores
  (`AshEnterprise.Credentialing.Actions.FindingContext`): a call with no run, or a malformed
  one, does nothing and writes nothing. A run with no ready workspace is told so.

  What the model is told is a map. A call the checkout or the file refuses (a path outside it,
  a stale digest, an edit that matches nothing or twice) is `{:ok, %{"status" => "refused",
  "reason" => ...}}`, not a failure of the invocation, so the model can change course; it is
  journaled as `:refused` or `:error`. The file's content and the edit's text are in the
  journal's sealed `args` and `result` only.
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Audit.Export).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Credentialing.Actions.FindingContext
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{ToolJournal, Workspace, WorkspaceFiles}

  @impl true
  def run(input, _opts, _context) do
    with {:ok, run} <- run(input),
         {:ok, workspace} <- workspace(run) do
      started = System.monotonic_time(:millisecond)
      outcome = call(input.action.name, input.arguments, run, workspace)
      journal(run, workspace, input, outcome, System.monotonic_time(:millisecond) - started)
    end
  end

  defp run(input) do
    case FindingContext.classify(input.context, input.tenant) do
      {:valid, %{run_id: run_id}} when is_binary(run_id) ->
        case Execution.list_agent_runs(
               authorize?: false,
               tenant: input.tenant,
               query: [filter: [id: run_id], limit: 1]
             ) do
          {:ok, [run]} -> {:ok, run}
          _unreadable -> {:error, "the run of this call cannot be read"}
        end

      {:error, error} ->
        {:error, error}

      _no_run ->
        {:error, "a workspace tool is called by a run, and this call names none"}
    end
  end

  defp workspace(run) do
    Workspace
    |> Ash.Query.filter(run_id == ^run.id and status == :ready)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one(authorize?: false, tenant: run.organization_id)
    |> case do
      {:ok, nil} -> {:error, "this run has no ready workspace"}
      {:ok, workspace} -> {:ok, workspace}
      {:error, _unreadable} -> {:error, "the run's workspace cannot be read"}
    end
  end

  # Each outcome: {status, result map, paths, digest_before, digest_after}; the digests are of
  # file content and are taken here so the journal and the answer agree.
  defp call(:list_files, args, _run, ws) do
    case WorkspaceFiles.list(ws.path, args[:path]) do
      {:ok, files} -> %{status: :ok, result: %{"files" => files}, paths: []}
      {:error, reason} -> refused(reason, [])
    end
  end

  defp call(:read_file, %{path: path}, run, ws) do
    with {:ok, content} <- WorkspaceFiles.read(ws.path, path),
         {:ok, digest} <- ToolJournal.digest(run, content) do
      %{
        status: :ok,
        result: %{"path" => path, "content" => content, "digest" => digest},
        paths: [path]
      }
    else
      {:error, reason} -> refused(reason, [path])
    end
  end

  defp call(:edit_file, %{path: path} = args, run, ws) do
    old = args[:old] || ""

    with {:ok, abs} <- WorkspaceFiles.resolve(ws.path, path),
         :ok <- fresh(run, abs, args[:digest]),
         {:ok, %{before: before, after: changed}} <-
           WorkspaceFiles.edit(ws.path, path, %{old: old, new: args[:new] || ""}),
         {:ok, digest_before} <- ToolJournal.digest(run, before),
         {:ok, digest_after} <- ToolJournal.digest(run, changed) do
      %{
        status: :ok,
        result: %{"path" => path, "digest" => digest_after, "bytes" => byte_size(changed)},
        paths: [path],
        digest_before: digest_before,
        digest_after: digest_after
      }
    else
      {:error, reason} -> refused(reason, [path])
    end
  end

  # The digest the model read the file at, when it gives one, must still be the file's.
  defp fresh(_run, _abs, nil), do: :ok

  # `abs` is `WorkspaceFiles.resolve/2`'s, inside the run's own workspace.
  @sobelow_skip ["Traversal.FileModule"]
  defp fresh(run, abs, given) do
    with {:ok, content} <- File.read(abs),
         {:ok, current} <- ToolJournal.digest(run, content) do
      if current == given, do: :ok, else: {:error, :stale}
    else
      {:error, :enoent} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp refused(reason, paths) do
    status = if reason in [:bad_path, :stale, :exists], do: :refused, else: :error

    %{
      status: status,
      result: %{"status" => to_string(status), "reason" => describe(reason)},
      paths: paths
    }
  end

  defp describe(:bad_path), do: "the path is outside the workspace or not allowed"
  defp describe(:not_found), do: "there is no such file"
  defp describe(:too_large), do: "the file is too large to read or edit"
  defp describe(:not_text), do: "the file is not text"
  defp describe(:exists), do: "the file exists; to change it give the text to replace"
  defp describe(:no_match), do: "the text to replace is not in the file"
  defp describe(:ambiguous), do: "the text to replace is in the file more than once"
  defp describe(:stale), do: "the file changed since you read it; read it again"
  defp describe(:no_key), do: "the run's erasure scope has no live key to digest under"
  defp describe({:io, posix}), do: "the file could not be used (#{posix})"

  defp journal(run, workspace, input, outcome, duration) do
    fields = %{
      tool: to_string(input.action.name),
      args: sealed_args(input.arguments),
      status: outcome.status,
      result: Jason.encode!(outcome.result),
      paths: outcome.paths,
      duration_ms: duration,
      workspace_id: workspace.id,
      digest_before: Map.get(outcome, :digest_before),
      digest_after: Map.get(outcome, :digest_after)
    }

    case ToolJournal.record(run, fields) do
      {:ok, _row} -> {:ok, outcome.result}
      {:error, _error} -> {:error, "the call was made but could not be journaled"}
    end
  end

  defp sealed_args(arguments),
    do: Map.new(arguments, fn {key, value} -> {to_string(key), value} end)
end
