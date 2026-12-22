defmodule AshEnterprise.Acceptance.Certify do
  @moduledoc """
  A certifying run of one commit, in two halves.

  ## `compile/2`: on the certify job's runner

  Reads every recorded run under a directory (the Journeys job's `journey-runs`
  artifact), compiles the declared criteria (`config :ash_acceptance, specs:`) against
  the declared journeys with the configured judge (`config :ash_acceptance, :judge`,
  `config/runtime.exs`), and writes, into the output directory:

    * `candidate.json`: the candidate (`AshAcceptance.Candidate.encode/1`);
    * `runs/<run id>/<journey>/<locale>/`: each run the candidate used, manifest and
      figures, byte for byte, so a deployment can keep them before the gate reads them.

  Every model decision and verdict is recorded before it is used, in one of two ledgers:

    * given a `tenant` (a compile on a deployment we operate, with its database): this
      application's judgment ledger (`AshEnterprise.SystemOne.Judgment`, through
      `AshJudgments.Acceptance.Ledger`), a row of family `ash_acceptance` in that
      tenant, written by the system actor, beside every other observation;
    * with no tenant (the certify job's hosted runner, which holds no database of a
      deployment): `ledger.jsonl` in the output directory
      (`AshEnterprise.Acceptance.FileLedger`), which travels with the candidate in the
      job's artifact.

  Only first-attempt runs of the commit's own tree are evidence
  (`AshAcceptance.Evidence.Collect`): a run of another tree, a retried or flaky run, a
  pseudo-locale run that captured nothing, are listed in the candidate's `excluded`
  with their reasons and never read. A manifest that does not read refuses the whole
  compile, so nothing is silently left out.

  A judge that is unavailable (not configured, an endpoint down, a wrong canary, a
  digest that differs, a ledger that cannot write) stops the compile with
  `{:error, {:judge_unavailable, stop}}` and nothing is written: no other model is
  tried, and there is no partial candidate.

  ## `ingest/2`: on a deployment we operate

  Verifies the candidate, and the judge entries it rests on against it
  (`AshEnterprise.Acceptance.LedgerImport`): a file ledger beside it must hold every
  entry the candidate implies and nothing else, each unchanged; a candidate compiled
  into a judgment ledger must have its entries in the ingesting tenant's already. Then
  keeps each run the candidate names (`AshEnterprise.Journeys.RunStore`), checking each
  manifest hashes to the digest the candidate gives it, and, in one transaction, records
  the file ledger's entries in the tenant's judgment ledger (each one it already holds is
  skipped, so an ingest repeated adds nothing) and ingests the candidate
  (`AshEnterprise.Quality.ingest_certification_candidate/3`), by the `oban` system
  actor, authored by the person who started the certifying run. From there two people
  who hold the QA role review and sign it on `/app/certification/review`, and the
  release gate (`AshEnterprise.Quality.release_gate/2`) admits the tree.

  ## The tenant

  Both halves take the operating organization's id as the tenant (a compile only on a
  deployment), and refuse, before anything is written, an id that is not an active
  organization of this deployment: one that names none, or a deactivated or archived one.
  """

  require Ash.Query

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (as in AshEnterprise.Journeys.RunStore).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshAcceptance.{Candidate, Compile, Judge, Specs}
  alias AshAcceptance.Evidence.Run
  alias AshEnterprise.Acceptance.{EvidenceWorld, FileLedger, LedgerImport}
  alias AshEnterprise.Accounts
  alias AshEnterprise.Journeys.RunStore
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality
  alias AshEnterprise.Repo
  alias AshEnterprise.SystemOne.Judgment
  alias AshJourneys.Manifest

  # GAP: a compile from a directory of recorded runs, shared by hosts
  # (lukegalea/ash_acceptance#6). `compile/2` moves upstream at its second use; `ingest/2`
  # is this host's.

  @sha ~r/\A[0-9a-f]{40}\z/

  @doc """
  Compiles a candidate (see the moduledoc). `opts`: `commit` and `tree_id` (full SHAs,
  required), `out` (the output directory, required), `tenant` (the operating
  organization's id: record in its judgment ledger; default: the file ledger in `out`),
  `judge` (a keyword configuration; default `config :ash_acceptance, :judge`; its
  `ledger` is always the one `tenant` chooses), `specs` and `journeys` (module lists;
  default: configured).
  """
  @spec compile(Path.t(), keyword()) ::
          {:ok, %{candidate: Candidate.t(), out: Path.t(), used: [map()], excluded: [map()]}}
          | {:error, {:judge_unavailable, Judge.Stop.t()}}
          | {:error, String.t()}
  # The paths are the operator's (the task's --runs, --out and DIR) and the candidate's
  # own run ids, journeys and locales, which it verified; nothing a request carries
  # reaches here.
  @sobelow_skip ["Traversal.FileModule"]
  def compile(runs_dir, opts) do
    out = Keyword.fetch!(opts, :out)

    with :ok <- organization(opts[:tenant]),
         {:ok, tree} <- tree(opts),
         {:ok, declared} <- declared(opts[:specs]),
         {:ok, journeys} <- journeys(opts[:journeys]),
         {:ok, runs} <- runs(runs_dir),
         :ok <- fresh(out),
         {:ok, judge} <- judge(opts[:judge], ledger(opts[:tenant], out)),
         {:ok, candidate} <-
           Compile.run(declared, journeys, Enum.map(runs, &elem(&1, 1)),
             tree: tree,
             judge: judge,
             world: EvidenceWorld
           )
           |> stopped(),
         :ok <- copy_used(candidate, runs, out) do
      File.write!(Path.join(out, "candidate.json"), Candidate.encode(candidate))
      {:ok, %{candidate: candidate, out: out, used: candidate.runs, excluded: candidate.excluded}}
    end
  end

  defp tree(opts) do
    commit = opts[:commit]
    tree_id = opts[:tree_id]

    if is_binary(commit) and is_binary(tree_id) and Regex.match?(@sha, commit) and
         Regex.match?(@sha, tree_id),
       do: {:ok, %{commit: commit, id: tree_id}},
       else: {:error, "the commit and its tree must both be full 40-hex SHAs"}
  end

  defp declared(nil), do: Specs.declared() |> named("the acceptance criteria")
  defp declared(modules), do: Specs.declared(modules) |> named("the acceptance criteria")

  defp journeys(nil), do: AshJourneys.Lock.declared() |> named("the journeys")
  defp journeys(modules), do: AshJourneys.Lock.declared(modules) |> named("the journeys")

  defp named({:ok, value}, _what), do: {:ok, value}
  defp named({:error, problems}, what), do: {:error, "#{what} do not read: #{inspect(problems)}"}

  # Every manifest under `dir`, each with the directory it was read from.
  defp runs(dir) do
    dirs =
      dir
      |> Path.join("**/" <> Manifest.file_name())
      |> Path.wildcard(match_dot: true)
      |> Enum.map(&Path.dirname/1)
      |> Enum.sort()

    read = Enum.map(dirs, &{&1, Run.from_dir(&1)})

    case for({d, {:error, problem}} <- read, do: "#{d}: #{inspect(problem)}") do
      [] when dirs == [] ->
        {:error, "no run manifest under #{dir}"}

      [] ->
        {:ok, for({d, {:ok, run}} <- read, do: {d, run})}

      unreadable ->
        {:error, "run manifests that do not read: " <> Enum.join(unreadable, "; ")}
    end
  end

  @sobelow_skip ["Traversal.FileModule"]
  defp fresh(out) do
    cond do
      File.exists?(Path.join(out, "candidate.json")) ->
        {:error, "#{out} already holds a candidate; compile into an empty directory"}

      File.exists?(Path.join(out, "ledger.jsonl")) ->
        {:error, "#{out} already holds a ledger; compile into an empty directory"}

      true ->
        File.mkdir_p!(out)
        :ok
    end
  end

  defp judge(config, ledger),
    do: configured_judge(config || Application.get_env(:ash_acceptance, :judge), ledger)

  defp configured_judge(config, ledger) when is_list(config) do
    config
    |> Keyword.put(:ledger, ledger)
    |> Judge.load()
    |> stopped()
  end

  defp configured_judge(_none, _ledger),
    do: {:error, {:judge_unavailable, Judge.Stop.new(:config, :not_configured, "no judge")}}

  # On a deployment, the tenant's judgment ledger, written by the system actor; on the
  # certify job's hosted runner, which holds no database, the file beside the candidate.
  defp ledger(nil, out), do: {FileLedger, path: Path.join(out, "ledger.jsonl")}

  defp ledger(tenant, _out),
    do:
      {AshJudgments.Acceptance.Ledger,
       resource: Judgment, tenant: tenant, actor: SystemActor.system()}

  defp stopped({:error, %Judge.Stop{} = stop}), do: {:error, {:judge_unavailable, stop}}
  defp stopped({:error, message}) when is_binary(message), do: {:error, message}
  defp stopped(ok), do: ok

  @sobelow_skip ["Traversal.FileModule"]
  defp copy_used(candidate, runs, out) do
    by_key = Map.new(runs, fn {dir, run} -> {Run.key(run), dir} end)

    Enum.each(candidate.runs, fn used ->
      key = Map.take(used, ["run_id", "journey", "locale", "attempt"])
      from = Map.fetch!(by_key, key)
      to = run_dir(out, used)
      File.mkdir_p!(to)

      for file <- File.ls!(from),
          File.regular?(Path.join(from, file)),
          do: File.cp!(Path.join(from, file), Path.join(to, file))
    end)
  end

  @doc "Where a used run sits in a certifying run's output directory `out`."
  @spec run_dir(Path.t(), map()) :: Path.t()
  def run_dir(out, %{"run_id" => run_id, "journey" => journey, "locale" => locale}),
    do: Path.join([out, "runs", run_id, journey, locale])

  @doc "A refused compile's line for a log: `JUDGE_UNAVAILABLE stage=... reason=...`, or the message."
  @spec describe({:judge_unavailable, Judge.Stop.t()} | String.t()) :: String.t()
  def describe({:judge_unavailable, %Judge.Stop{} = stop}),
    do: "JUDGE_UNAVAILABLE stage=#{stop.stage} reason=#{stop.reason}: #{Judge.Stop.message(stop)}"

  def describe(message) when is_binary(message), do: message

  # --- on a deployment ----------------------------------------------------------------

  @doc """
  Keeps the runs a certifying run's output directory `dir` holds, records its judge
  entries and ingests its candidate (see the moduledoc). `opts`: `tenant` (the operating
  organization's id) and `author_id` (the person who started the run), both required;
  `line` (default `"main"`). The candidate's `:ledger` metadata says how many judge
  entries were recorded (`imported`) and how many the ledger already held (`held`).
  """
  @spec ingest(Path.t(), keyword()) :: {:ok, struct()} | {:error, String.t()}
  def ingest(dir, opts) do
    tenant = Keyword.fetch!(opts, :tenant)
    author_id = Keyword.fetch!(opts, :author_id)

    with :ok <- organization(tenant),
         {:ok, json} <- read_candidate(dir),
         {:ok, ledger} <- LedgerImport.plan(dir, json, tenant),
         :ok <- keep_runs(dir, json["runs"] || []) do
      params = if opts[:line], do: %{line: opts[:line]}, else: %{}

      # The judge entries and the candidate they stand behind, both or neither.
      Repo.transaction(fn -> record_and_ingest(ledger, json, author_id, params, tenant) end)
      |> transacted()
    end
  end

  defp record_and_ingest(ledger, json, author_id, params, tenant) do
    with {:ok, recorded} <- LedgerImport.record(ledger, tenant),
         {:ok, candidate} <- ingest_candidate(json, author_id, params, tenant) do
      Ash.Resource.put_metadata(candidate, :ledger, recorded)
    else
      {:error, message} -> Repo.rollback(message)
    end
  end

  # An Ash action that fails inside the transaction rolls it back with its own error.
  defp transacted({:ok, candidate}), do: {:ok, candidate}
  defp transacted({:error, message}) when is_binary(message), do: {:error, message}

  defp transacted({:error, error}),
    do: {:error, Exception.message(Ash.Error.to_error_class(error))}

  defp ingest_candidate(json, author_id, params, tenant) do
    case Quality.ingest_certification_candidate(json, author_id, params,
           actor: SystemActor.oban(),
           tenant: tenant
         ) do
      {:ok, candidate} -> {:ok, candidate}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  # The tenant a compile records in, or an ingest keeps in, is an active organization of
  # this deployment, resolved before anything is written: an id that names none, or one
  # deactivated or archived, is refused. The ledger's `organization_id` carries no
  # foreign key (no tenant column of this application does: tenancy is the platform
  # base's attribute, not a relationship), so this is where an unknown tenant stops.
  defp organization(nil), do: :ok

  defp organization(id) do
    case Accounts.get_organization(id,
           actor: SystemActor.system(),
           query: [select: [:id, :lifecycle_status]]
         ) do
      {:ok, %{lifecycle_status: :active}} ->
        :ok

      {:ok, %{lifecycle_status: status}} ->
        {:error, "organization #{id} is #{status}: nothing is recorded or kept in it"}

      {:error, _} ->
        {:error, "no organization #{id} on this deployment: nothing is recorded or kept in it"}
    end
  end

  @sobelow_skip ["Traversal.FileModule"]
  defp read_candidate(dir) do
    with {:ok, bytes} <- File.read(Path.join(dir, "candidate.json")),
         {:ok, json} <- Jason.decode(bytes),
         :ok <- Candidate.verify(json) do
      {:ok, json}
    else
      {:error, reason} when is_binary(reason) ->
        {:error, "the candidate does not verify: #{reason}"}

      {:error, reason} ->
        {:error, "the candidate does not read: #{inspect(reason)}"}
    end
  end

  defp keep_runs(dir, runs) do
    Enum.reduce_while(runs, :ok, fn run, :ok ->
      case keep_run(run_dir(dir, run), run) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp keep_run(run_dir, %{"manifest_sha256" => sha} = run) do
    case RunStore.put(run_dir) do
      {:ok, ^sha} ->
        :ok

      {:ok, other} ->
        {:error, "#{run_dir}: the manifest hashes to #{other}, the candidate says #{sha}"}

      {:error, {:refused, :duplicate_run, _message}} ->
        kept_as(run, sha)

      {:error, {:refused, code, message}} ->
        {:error, "#{run_dir}: refused (#{code}): #{message}"}

      {:error, error} ->
        {:error, "#{run_dir}: #{inspect(error)}"}
    end
  end

  # A run kept by an earlier ingest of the same tree is the same run only when its
  # manifest is the same bytes.
  defp kept_as(run, sha) do
    kept =
      Quality.JourneyRun
      |> Ash.Query.filter(
        run_id == ^run["run_id"] and journey == ^run["journey"] and locale == ^run["locale"] and
          attempt == ^run["attempt"]
      )
      |> Ash.read_one!(actor: SystemActor.oban())

    if kept && kept.manifest_sha256 == sha,
      do: :ok,
      else:
        {:error,
         "run #{run["run_id"]} #{run["journey"]} (#{run["locale"]}) is already kept with another manifest"}
  end
end
