defmodule AshEnterprise.Execution.RecordFilePatches do
  @moduledoc """
  When a coder run completes, take its workspace's change and keep it as the run's patch set
  (`AshEnterprise.Execution.FilePatches`, ADR 0082), so the edit set's file edits stop reading
  "not recorded".

  Reads the diff of the workspace against its stated base (`WorkspaceDiff`), splits it and writes
  it as the run, under the run's correlation id and its erasure scope (`FilePatch` takes the
  scope from the run). Every answer says what happened, and none writes a partial set:

    * `{:ok, :recorded, n}`: `n` files, written together or not at all;
    * `{:ok, :already_recorded}`: the run has a patch set; a second call writes nothing, so a
      re-run never duplicates rows;
    * `{:ok, :no_workspace}`: the run worked in none;
    * `{:ok, :no_changes}`: the diff holds no file. Nothing is written, and the edit set keeps
      reading "not recorded": with no table to say "recorded, empty", an empty diff and a missing
      one cannot be told apart later, so the reader is not told "no changes";
    * `{:error, reason}`: the workspace or its base could not be read, git failed, or the write
      failed. Nothing is written and the edit set stays incomplete.
  """

  require Ash.Query

  alias AshEnterprise.Execution.{FilePatch, FilePatches, Workspace, WorkspaceDiff}
  alias AshEnterprise.Platform.{Correlation, SystemActor}

  require Logger

  @type result ::
          {:ok, :recorded, non_neg_integer()}
          | {:ok, :already_recorded | :no_workspace | :no_changes}
          | {:error, term()}

  @spec run(map()) :: result()
  def run(%{status: :completed} = run) do
    opts = [actor: SystemActor.oban(), tenant: run.organization_id]

    with {:ok, workspace} <- workspace(run),
         :ok <- not_recorded(run, opts),
         {:ok, diff} <- WorkspaceDiff.read(workspace) do
      record(run, workspace, diff, opts)
    else
      :already_recorded -> {:ok, :already_recorded}
      :no_workspace -> {:ok, :no_workspace}
      {:error, _reason} = error -> error
    end
  rescue
    error -> {:error, error}
  end

  def run(_run), do: {:error, :not_completed}

  @doc "`run/1`, logging what it could not do. A run's completion never waits on this."
  @spec run_logged(map()) :: result()
  def run_logged(run) do
    case run(run) do
      {:error, reason} = error ->
        Logger.warning("file patches of run #{run.id} not recorded: #{inspect(reason)}")
        error

      ok ->
        ok
    end
  end

  defp workspace(run) do
    Workspace
    |> Ash.Query.filter(run_id == ^run.id)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one(authorize?: false, tenant: run.organization_id)
    |> case do
      {:ok, nil} -> :no_workspace
      {:ok, workspace} -> {:ok, workspace}
      {:error, _unreadable} -> {:error, :workspace_unreadable}
    end
  end

  defp not_recorded(run, _opts) do
    FilePatch
    |> Ash.Query.filter(run_id == ^run.id)
    |> Ash.exists?(authorize?: false, tenant: run.organization_id)
    |> if(do: :already_recorded, else: :ok)
  end

  defp record(_run, _workspace, diff, _opts) when diff in ["", nil], do: {:ok, :no_changes}

  defp record(run, workspace, diff, opts) do
    Correlation.with_correlation(run.correlation_id || Correlation.id(), fn ->
      case FilePatches.record(run.id, workspace.id, diff, opts) do
        {:ok, []} -> {:ok, :no_changes}
        {:ok, rows} -> {:ok, :recorded, length(rows)}
        {:error, _error} -> lost_race_or_failed(run)
      end
    end)
  end

  # Two completions racing: the loser's insert is refused by the run-and-path identity, and
  # the set the winner wrote stands. Anything else is a failure, and nothing was written.
  defp lost_race_or_failed(run) do
    case not_recorded(run, []) do
      :already_recorded -> {:ok, :already_recorded}
      :ok -> {:error, :record_failed}
    end
  end
end
