defmodule AshEnterprise.Planning.CheckPipeline do
  @moduledoc """
  Turns a solved run's sealed result into checked `Candidate` rows (ADR 0062), through the
  package loop's `AshPlanning.Loop.check/5` with the run's model,
  `AshEnterprise.Planning.PersonalWeek`.

      CheckPipeline.process(run) :: :ok | {:error, term}

  Called by `RunWorker` after `Run.record_result` with `solve_status` `:optimal` or
  `:feasible`. For every candidate in the decrypted `result_payload`
  (`%{"candidates" => [%{"index", "data", "objective", "checker_output", "checker_ok"}]}`),
  best first and indexed from 0, the loop proposes it (as the `oban` machinery actor: the
  assignments lifted from the solver's arrays and sealed, plus the unresolved obligations,
  ids and reason codes only) and records two verdicts kept apart in a create-only
  `CheckResult`:

    * the MiniZinc checker's: the one the backend recorded while solving (`checker_ok`), or
      the version's checker model run against the problem plus the candidate's variables
      through the run's backend (proven unsatisfiable is `:incorrect`);
    * the independent validator's: the module the pinned `ModelVersion` names, loaded here
      from the version's validator file once `SolverSession.model_paths/1` has verified its
      hash. It shares no code with the model or the checker.

  `Candidate.record_check` records the combination: `:correct` only when both are.
  Idempotent per `(run_id, index)`.

  ## Lineage

  One OpenLineage run per solve/check job (`planning` / `solve_check`, run id derived from the
  run id as the correlation), `COMPLETE` or `FAIL`, carrying ONLY the digest facet
  `AshOpenLineage.Event.snapshot_facet/2`: `digest`, `purpose`, `input_count`,
  `definition_kinds`. Never actor, tenant or data; the tenant goes to the store as transport
  metadata, not into the event. The run's `world` travels as the transport's
  `execution_context`, so a scenario's event is stored labelled `scenario` and is never
  posted to an OpenLineage backend.
  """

  require Logger

  alias AshEnterprise.Planning.{
    Candidate,
    CheckResult,
    ModelVersion,
    PersonalWeek,
    Run,
    SnapshotBuilder,
    SolverSession
  }

  alias AshEnterprise.Platform.SystemActor

  @job_namespace "planning"
  @job_name "solve_check"

  # A planning run's `world` as the execution context its event states (ADR 0080).
  @contexts %{operational: :live, scenario: :scenario}

  @spec process(struct()) :: :ok | {:error, term()}
  def process(%Run{} = run) do
    tenant = run.organization_id

    with {:ok, result} <- result(run),
         {:ok, payload} <- SnapshotBuilder.problem_payload(run),
         {:ok, snapshot} <- AshPlanning.Snapshot.from_payload(payload),
         {:ok, version} <-
           Ash.get(ModelVersion, run.model_version_id, tenant: tenant, authorize?: false),
         {:ok, paths} <- SolverSession.model_paths(version),
         {:ok, _validator} <- load_validator(version, paths.validator) do
      outcome =
        AshPlanning.Loop.check(run, payload, candidates(result), PersonalWeek,
          actor: SystemActor.oban(),
          tenant: tenant,
          candidate: Candidate,
          check_result: CheckResult,
          backend: backend(run),
          model_version: version
        )

      emit(run, snapshot, outcome)
      outcome
    else
      {:error, reason} = error ->
        Logger.warning("planning check pipeline failed for run #{run.id}: #{inspect(reason)}")
        error
    end
  end

  # ── result ─────────────────────────────────────────────────────────────────

  defp result(run) do
    with {:ok, binary} <- SnapshotBuilder.unseal(run, :result_payload, run.organization_id),
         {:ok, %{} = result} <- Jason.decode(binary, floats: :decimals) do
      {:ok, result}
    else
      {:ok, _} -> {:error, :result_unreadable}
      {:error, %Jason.DecodeError{}} -> {:error, :result_unreadable}
      {:error, reason} -> {:error, reason}
    end
  end

  # The recorded candidates as the loop reads them: the backend's verdict under `checker_ok?`.
  defp candidates(%{"candidates" => candidates}) when is_list(candidates) do
    Enum.map(candidates, fn candidate ->
      %{
        index: candidate["index"],
        data: candidate["data"] || %{},
        checker_output: candidate["checker_output"],
        checker_ok?: Map.get(candidate, "checker_ok", candidate["checker_ok?"])
      }
    end)
  end

  defp candidates(_result), do: []

  defp backend(run) do
    name = get_in(run.backend || %{}, ["backend"]) || "solverl"

    SolverSession.config(:backends, %{"solverl" => AshPlanning.Backend.Solverl})
    |> Map.get(name, AshPlanning.Backend.Solverl)
  end

  # ── independent validator ──────────────────────────────────────────────────

  # Compiles the pinned validator file when its module is not loaded yet. The file's hash was
  # verified by `SolverSession.model_paths/1`; the module must be the one the version names.
  defp load_validator(%ModelVersion{validator_module: name}, path) do
    module = Module.concat([name])

    cond do
      validator?(module) ->
        {:ok, module}

      File.regular?(path) ->
        modules = path |> Code.compile_file() |> Enum.map(&elem(&1, 0))

        if module in modules and validator?(module),
          do: {:ok, module},
          else: {:error, :validator_missing}

      true ->
        {:error, :validator_missing}
    end
  rescue
    _ -> {:error, :validator_missing}
  end

  defp validator?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :validate, 2)

  # ── lineage ────────────────────────────────────────────────────────────────

  # ONE run per solve/check job; the digest facet only. Observational: a transport or facet
  # problem is logged, never allowed to undo checked candidates.
  defp emit(run, snapshot, outcome) do
    type = if outcome == :ok, do: :complete, else: :fail
    run_id = AshOpenLineage.run_id(run.id, @job_namespace, @job_name)

    opts =
      [
        event_type: type,
        job_namespace: @job_namespace,
        job_name: @job_name,
        inputs: [],
        outputs: [],
        producer_name: "#{@job_namespace}.#{@job_name}",
        run_id: run_id,
        correlation_id: run.id
      ] ++ if(type == :fail, do: [error_message: "check_pipeline_failed"], else: [])

    event =
      opts
      |> AshOpenLineage.Event.run_event()
      |> put_in(
        ["run", "facets", AshOpenLineage.Event.snapshot_facet_name()],
        AshOpenLineage.Event.snapshot_facet(snapshot)
      )

    AshOpenLineage.Transport.dispatch(AshOpenLineage.transport(), event, %{
      tenant: run.organization_id,
      execution_context: Map.get(@contexts, run.world)
    })
  rescue
    error -> Logger.warning("planning lineage emit failed: #{Exception.message(error)}")
  end
end
