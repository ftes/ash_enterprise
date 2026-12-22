defmodule AshEnterprise.Journeys.RunStore do
  @moduledoc """
  Keeps every run a journey runner recorded (`AshJourneys.RunStore`): one
  `AshEnterprise.Quality.JourneyRun` per run, its manifest's bytes and each figure's bytes
  as immutable versions in the evidence store (`ash_evidence`).

      RunStore.put("tmp/journeys/runs/ci-123/revoke_a_leavers_access/en")
      #=> {:ok, manifest_sha256}

      RunStore.fetch(manifest_sha256)

  ## What it writes

    * The manifest's bytes as one `AshEvidence.DocumentVersion` of kind
      `"journey-run-manifest"` (`manifest_kind/0`), and each figure's as one of kind
      `"journey-figure"` (`AshEnterprise.Journeys.FigureStore.kind/0`), addressed by
      their SHA-256: the same bytes are one version, however many runs wrote them. A
      version is never updated. Each is read back after it is written, and its bytes
      must hash to the digest it was written under.
    * One `JourneyRun` row for the run, by the `oban` system actor, keyed by the run's
      id, journey, locale and attempt (`AshJourneys.RunEvidence.key/1`). Its `evidence`
      and `reasons` are `AshJourneys.RunEvidence.classify/1`'s.

  The versions are written before the row. A run refused after them (its key was kept
  meanwhile) leaves versions of bytes only: nothing refers to them, and storing the same
  bytes again finds them.

  ## What it refuses

  Every refusal is `{:error, {:refused, code, message}}` and writes no row
  (`AshJourneys.RunStore.refusal_codes/0`):

    * `:unreadable`: no manifest, or one that does not read
      (`AshJourneys.Manifest.decode/1`): over a bound, holding a token-shaped value, an
      operated run that captured;
    * `:unknown_tree`: the run's tree names no full commit SHA;
    * `:duplicate_run`: a run under the same key is already kept, whatever its bytes;
    * `:missing_figure`, `:figure_mismatch`: a figure the manifest names is not in the
      directory, or does not hash to the manifest's `file_sha256`;
    * `:digest_mismatch`: a version read back does not hash to its digest.

  A run from a dirty tree, a retried or flaky run, one that captured nothing or errored
  is kept, marked not evidence.
  """

  @behaviour AshJourneys.RunStore

  require Ash.Query

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see AshEnterprise.Guides).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Journeys.FigureStore
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality.JourneyRun
  alias AshEvidence.DocumentVersion
  alias AshJourneys.{Manifest, RunEvidence}

  @manifest_kind "journey-run-manifest"

  @doc "The document version kind run manifests are stored as."
  @spec manifest_kind() :: String.t()
  def manifest_kind, do: @manifest_kind

  @doc """
  Keeps the run whose manifest and figures are in `dir`. Returns its manifest's SHA-256.
  """
  @impl AshJourneys.RunStore
  def put(dir, _opts \\ []) when is_binary(dir) do
    with {:ok, bytes, manifest} <- manifest(dir),
         {:ok, tree} <- known_tree(manifest),
         classified = RunEvidence.classify(manifest),
         :ok <- not_kept(classified.key),
         {:ok, figures} <- figures(dir, manifest),
         {:ok, manifest_sha256} <- store(@manifest_kind, bytes),
         {:ok, figures} <- store_figures(figures) do
      record(manifest, tree, classified, manifest_sha256, figures)
    end
  end

  @doc "The manifest bytes stored under `ref`, its SHA-256."
  @impl AshJourneys.RunStore
  def fetch(ref) when is_binary(ref) do
    case version(ref) do
      {:ok, %DocumentVersion{kind: @manifest_kind, bytes: bytes}} -> {:ok, bytes}
      {:ok, _none_or_other_kind} -> {:error, :not_found}
      {:error, error} -> {:error, error}
    end
  end

  defp manifest(dir) do
    with {:ok, bytes} <- read(Path.join(dir, Manifest.file_name()), :unreadable),
         {:ok, manifest} <- decoded(bytes) do
      {:ok, bytes, manifest}
    end
  end

  defp decoded(bytes) do
    case Manifest.decode(bytes) do
      {:ok, manifest} ->
        {:ok, manifest}

      {:error, problems} ->
        refuse(:unreadable, "the manifest does not read: " <> Enum.join(problems, "; "))
    end
  end

  defp known_tree(%Manifest{tree: %{commit: commit} = tree}) when is_binary(commit) do
    if Manifest.full_sha?(commit),
      do: {:ok, tree},
      else: refuse(:unknown_tree, "the run's tree names no full commit SHA (#{inspect(commit)})")
  end

  defp known_tree(_manifest),
    do: refuse(:unknown_tree, "the run does not say which tree it ran from")

  defp not_kept(key) do
    case kept(key) do
      {:ok, nil} ->
        :ok

      {:ok, _run} ->
        refuse(:duplicate_run, "a run is already kept as #{describe(key)}")

      {:error, error} ->
        {:error, error}
    end
  end

  defp kept(key) do
    JourneyRun
    |> Ash.Query.filter(
      run_id == ^key.run_id and journey == ^key.journey and locale == ^key.locale and
        attempt == ^key.attempt
    )
    |> Ash.read_one(actor: SystemActor.oban())
  end

  defp describe(key),
    do: "run #{key.run_id}, #{key.journey} (#{key.locale}), attempt #{key.attempt}"

  # Each figure the manifest names, read from the directory and checked against it.
  defp figures(dir, manifest) do
    manifest.steps
    |> Enum.flat_map(fn step -> Enum.map(step.figures, &{Manifest.figure_key(step, &1), &1}) end)
    |> all_ok(fn {key, figure} ->
      with {:ok, bytes} <- read(Path.join(dir, figure.file), :missing_figure),
           :ok <- hashes_to(bytes, figure.file_sha256, key) do
        {:ok, {key, figure.file_sha256, bytes}}
      end
    end)
  end

  # The directory is the operator's, who names the run directory to keep, and the
  # manifest reader admits only a plain file name for a figure; nothing a request
  # carries reaches here.
  @sobelow_skip ["Traversal.FileModule"]
  defp read(path, code) do
    case File.read(path) do
      {:ok, bytes} -> {:ok, bytes}
      {:error, reason} -> refuse(code, "#{Path.basename(path)} could not be read: #{reason}")
    end
  end

  defp hashes_to(bytes, expected, key) do
    case sha256(bytes) do
      ^expected ->
        :ok

      actual ->
        refuse(
          :figure_mismatch,
          "figure #{key} hashes to #{actual}, the manifest says #{expected}"
        )
    end
  end

  defp store_figures(figures) do
    all_ok(figures, fn {key, sha, bytes} ->
      with {:ok, ^sha} <- store(FigureStore.kind(), bytes),
           do: {:ok, %{"key" => key, "file_sha256" => sha}}
    end)
  end

  # Writes the bytes as a version of `kind` unless the store holds them, then reads the
  # version back: its bytes must hash to the digest.
  defp store(kind, bytes) do
    sha = sha256(bytes)

    with {:ok, _version} <- ingest(kind, bytes, sha),
         {:ok, %DocumentVersion{} = version} <- version(sha) do
      if version.kind == kind and sha256(version.bytes) == sha,
        do: {:ok, sha},
        else:
          refuse(
            :digest_mismatch,
            "the #{kind} version read back under #{sha} does not hash to it"
          )
    else
      {:ok, nil} -> refuse(:digest_mismatch, "no #{kind} version reads back under #{sha}")
      {:error, _} = error -> error
    end
  end

  defp ingest(kind, bytes, sha) do
    case version(sha) do
      {:ok, nil} ->
        AshEvidence.Domain.ingest_document(kind, bytes, sha)

      {:ok, %DocumentVersion{kind: ^kind} = version} ->
        {:ok, version}

      {:ok, %DocumentVersion{kind: other}} ->
        refuse(:digest_mismatch, "the bytes are stored as #{other}")

      {:error, error} ->
        {:error, error}
    end
  end

  defp version(sha256) do
    DocumentVersion
    |> Ash.Query.filter(sha256 == ^sha256 and is_nil(tenant))
    |> Ash.read_one()
  end

  defp record(manifest, tree, classified, manifest_sha256, figures) do
    key = classified.key

    input = %{
      run_id: key.run_id,
      journey: key.journey,
      locale: key.locale,
      attempt: key.attempt,
      commit: tree.commit,
      tree_id: if(Manifest.full_sha?(tree.id), do: tree.id),
      clean: tree.clean,
      environment: manifest.environment,
      stack: manifest.stack,
      status: manifest.status,
      evidence: classified.evidence?,
      reasons:
        Enum.map(classified.reasons, fn {code, message} ->
          %{"code" => Atom.to_string(code), "message" => message}
        end),
      manifest_sha256: manifest_sha256,
      figures: figures
    }

    JourneyRun
    |> Ash.Changeset.for_create(:record, input, actor: SystemActor.oban())
    |> Ash.create()
    |> case do
      {:ok, _run} ->
        {:ok, manifest_sha256}

      {:error, error} ->
        if duplicate?(error),
          do: refuse(:duplicate_run, "a run is already kept as #{describe(key)}"),
          else: {:error, error}
    end
  end

  # The identity caught a run kept between the check and the write.
  defp duplicate?(%Ash.Error.Invalid{errors: errors}),
    do:
      Enum.any?(
        errors,
        &match?(%Ash.Error.Changes.InvalidAttribute{private_vars: [{:constraint, _} | _]}, &1)
      ) or
        Enum.any?(errors, &(Exception.message(&1) =~ "has already been taken"))

  defp duplicate?(_error), do: false

  defp all_ok(items, fun) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, result} -> {:cont, {:ok, [result | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, results} -> {:ok, Enum.reverse(results)}
      error -> error
    end
  end

  defp refuse(code, message), do: {:error, {:refused, code, message}}

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
end
