defmodule AshEnterprise.Acceptance.FileLedger do
  @moduledoc """
  The ledger a certifying run records every model decision and verdict in
  (`AshAcceptance.Ledger`), before the compile uses it: one JSON object per line, in a
  file beside the candidate, written with `O_SYNC`, so `record/2` answers `:ok` only once
  the line is on disk.

  The certify job runs on a hosted runner that holds no database of a deployment we
  operate, so the ledger travels with the candidate as a file in the job's artifact
  (`mix ash_enterprise.certify.compile` writes `ledger.jsonl` next to `candidate.json`).
  A write that fails stops the compile (`AshAcceptance.Judge.Stop`, stage `:ledger`):
  a model answer that is not recorded is not used.

  A deployment imports these lines into its judgment ledger when it ingests the
  candidate (`mix ash_enterprise.certification.ingest`), after checking every line
  against the candidate (`AshEnterprise.Acceptance.LedgerImport`).

  Options: `path` (required), the file to append to; its directory must exist.
  """

  # GAP: a file ledger shared by hosts (lukegalea/ash_acceptance#6); it moves upstream at
  # its second use.

  @behaviour AshAcceptance.Ledger

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @impl true
  def configure(opts) do
    case opts[:path] do
      path when is_binary(path) and path != "" ->
        if File.dir?(Path.dirname(path)),
          do: {:ok, %{path: path}},
          else: {:error, {:invalid_config, "the ledger's directory does not exist: #{path}"}}

      _ ->
        {:error, {:not_configured, "the file ledger needs a path"}}
    end
  end

  # The path is the compile's own output directory, named by the operator.
  @sobelow_skip ["Traversal.FileModule"]
  @impl true
  def record(%{path: path}, entry) when is_map(entry) do
    line = [Jason.encode!(entry), ?\n]

    case File.open(path, [:append, :binary, :sync]) do
      {:ok, io} ->
        try do
          IO.binwrite(io, line)
        after
          File.close(io)
        end

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end
end
