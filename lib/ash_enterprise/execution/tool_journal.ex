defmodule AshEnterprise.Execution.ToolJournal do
  @moduledoc """
  Writes one `AshEnterprise.Execution.ToolCall` row as each workspace tool call ends (ADR 0056,
  ADR 0082), as the machinery, under the run's correlation id and erasure scope.

  **Order.** `seq` is the run's next number; two calls of one model turn that end together can
  ask for the same one, so a clash on the run-and-seq identity is retried with the next number.

  **Digests.** `digest/2` is an HMAC of a file's content under the run's erasure-scope digest
  key (`AshEnterprise.Execution.DigestKey`), never a bare hash: a digest of known content cannot
  be checked by guessing once the scope is shredded. `digest_before` and `digest_after` are
  those digests of the file a call changed, before and after; a call that changed nothing has
  neither. They replace the per-call digests a harness otherwise keeps in process memory, so a
  restart loses nothing and another process sees them.
  """

  require Ash.Query

  alias AshAgent.Digest
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.DigestKey
  alias AshEnterprise.Platform.{Correlation, SystemActor}

  @attempts 5

  @doc "The keyed digest of `content` under `run`'s scope, or `{:error, :no_key}`."
  @spec digest(map(), binary() | nil) :: {:ok, String.t() | nil} | {:error, :no_key}
  def digest(_run, nil), do: {:ok, nil}

  def digest(run, content) when is_binary(content) do
    case DigestKey.digest_key(%{erasure_scope_id: run.erasure_scope_id}) do
      {:ok, key} -> {:ok, Digest.hmac_hex(key, %{"sha256" => sha256(content)})}
      {:error, _no_key} -> {:error, :no_key}
    end
  end

  @doc """
  Journals one call. `fields` holds `:tool`, `:args`, `:status` (default `:ok`), `:result`,
  `:paths`, `:digest_before`, `:digest_after`, `:duration_ms` and `:workspace_id`.
  """
  @spec record(map(), map()) :: {:ok, struct()} | {:error, term()}
  def record(run, fields) do
    opts = [actor: SystemActor.oban(), tenant: run.organization_id]

    Correlation.with_correlation(run.correlation_id || Correlation.id(), fn ->
      attempt(run, fields, opts, @attempts)
    end)
  end

  defp attempt(run, fields, opts, left) do
    attrs = Map.merge(fields, %{run_id: run.id, seq: next_seq(run, opts)})

    case Execution.record_tool_call(attrs, opts) do
      {:ok, row} -> {:ok, row}
      {:error, _clash} when left > 1 -> attempt(run, fields, opts, left - 1)
      {:error, error} -> {:error, error}
    end
  end

  defp next_seq(run, opts) do
    max =
      Execution.ToolCall
      |> Ash.Query.filter(run_id == ^run.id)
      |> Ash.Query.sort(seq: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(Keyword.put(opts, :authorize?, false))

    if max, do: max.seq + 1, else: 1
  end

  defp sha256(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
end
