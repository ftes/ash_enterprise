defmodule AshEnterprise.Journeys.OperatedRun.Changes.Finish do
  @moduledoc """
  Finishes an operated run (`AshEnterprise.Journeys.OperatedRun`) with the runner's manifest:
  proves it from what this deployment recorded (`AshEnterprise.Journeys.OperatedProof`),
  dates it by this deployment's clock and records it (`AshEnterprise.Journeys.EvidenceSink`).

  A second finish, or a finish by anyone but the run's administrator persona, is an error and
  writes nothing. Everything else closes the run with an outcome (see the resource's
  moduledoc).

  Before its transaction, the finish of an open run inside its window lets the processes the
  journey expects get where they are going (`OperatedProof.settle/3`, at most
  `OperatedRun.settle_ms/0`): the job that advances a process to its task runs only once
  its start has committed, so inside the transaction it would never be seen.

  After its transaction, a finish that closed the run closes what the run's walk opened
  (`close_walk`, `AshEnterprise.Journeys.OperatedRun.Changes.CloseWalk`), as the same
  administrator persona, whatever the outcome, and answers the run as that left it. The
  outcome, proof and evidence were committed first, so nothing the cleanup does changes
  them; if the cleanup itself errors, the finish still answers the run it closed, and the
  error is logged.
  """

  use Ash.Resource.Change

  require Ash.Query
  require Logger

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Compliance
  alias AshEnterprise.Journeys.{EvidenceSink, OperatedProof, OperatedRun, OperatedTenant}
  alias AshJourneys.Manifest

  @impl true
  def change(changeset, _opts, context) do
    changeset
    |> Ash.Changeset.before_transaction(&settle(&1, context.actor))
    |> Ash.Changeset.before_action(&finish(&1, context.actor))
    |> Ash.Changeset.after_transaction(&close_walk(&1, &2, context.actor))
  end

  # Only for the finish that closed the run: a refused second finish closes nothing.
  defp close_walk(changeset, {:ok, %{finished_at: %DateTime{}} = run}, actor)
       when changeset.data.finished_at == nil do
    case Compliance.close_operated_run_walk(run, actor: actor, tenant: run.organization_id) do
      {:ok, closed} ->
        {:ok, closed}

      {:error, error} ->
        Logger.warning(
          "operated run #{run.id}: what its walk opened was not closed: " <>
            Exception.message(error)
        )

        {:ok, run}
    end
  end

  defp close_walk(_changeset, result, _actor), do: result

  # Only for a finish that will be judged; what it found is judged in `finish/2`.
  defp settle(changeset, actor) do
    run = changeset.data
    deadline = System.monotonic_time(:millisecond) + OperatedRun.settle_ms()

    with nil <- run.finished_at,
         true <- actor != nil and Map.get(actor, :id) == OperatedRun.administrator(run),
         :ok <- in_window(run, DateTime.utc_now()),
         {:ok, journey} <- journey(run) do
      OperatedProof.settle(
        journey,
        %{tenant: run.organization_id, begun_at: run.begun_at, bindings: bindings(run)},
        deadline
      )
    end

    changeset
  end

  defp finish(changeset, actor) do
    run = changeset.data

    cond do
      run.finished_at != nil ->
        Ash.Changeset.add_error(changeset,
          message: "run #{run.id} was already finished (#{run.outcome}); a run is finished once"
        )

      actor == nil or Map.get(actor, :id) != OperatedRun.administrator(run) ->
        Ash.Changeset.add_error(changeset,
          message: "a run is finished by the administrator persona that began it"
        )

      true ->
        now = DateTime.utc_now()
        manifest = Ash.Changeset.get_argument(changeset, :manifest)

        case outcome(run, manifest, now) do
          {:error, error} ->
            Ash.Changeset.add_error(changeset, message: error)

          {outcome, reasons, details} ->
            Ash.Changeset.force_change_attributes(
              changeset,
              Map.merge(%{finished_at: now, outcome: outcome, reasons: reasons}, details)
            )
        end
    end
  end

  defp outcome(run, json, now) do
    with :ok <- in_window(run, now),
         {:ok, journey} <- journey(run),
         {:ok, manifest} <- read(json),
         :ok <- of_this_run(manifest, run),
         {:ok, manifest, details} <- proven(manifest, journey, run, now) do
      record(manifest, journey, run, now, details)
    else
      {:refused, reasons} -> {:refused, reasons, %{}}
      {:errored, reasons, details} -> {:errored, reasons, details}
    end
  end

  defp in_window(run, now) do
    limit = OperatedRun.window_minutes() * 60

    if DateTime.diff(now, run.begun_at, :second) <= limit,
      do: :ok,
      else:
        {:refused,
         [
           "the run was finished #{DateTime.diff(now, run.begun_at, :second)}s after it began, " <>
             "outside its #{OperatedRun.window_minutes()}-minute window"
         ]}
  end

  defp journey(run) do
    case Map.fetch(OperatedTenant.journeys(), run.journey) do
      {:ok, journey} ->
        {:ok, journey}

      :error ->
        {:refused, ["journey #{run.journey} is no longer one this deployment runs operated"]}
    end
  end

  defp read(json) do
    case Manifest.from_json(json) do
      {:ok, manifest} ->
        {:ok, manifest}

      {:error, problems} ->
        {:refused, Enum.map(problems, &("the manifest does not read: " <> &1))}
    end
  end

  defp of_this_run(manifest, run) do
    case Enum.filter(identity(manifest, run) ++ commits(manifest, run), &is_binary/1) do
      [] -> :ok
      reasons -> {:refused, reasons}
    end
  end

  defp identity(manifest, run) do
    [
      manifest.environment != :operated &&
        "the manifest is of a #{manifest.environment} run, not an operated one",
      manifest.journey != run.journey &&
        "the manifest is of journey #{manifest.journey}, not #{run.journey}",
      manifest.locale != run.locale &&
        "the manifest is in locale #{manifest.locale}, not #{run.locale}",
      manifest.version != run.version &&
        "the manifest is of version #{manifest.version}, not #{run.version}",
      manifest.declaration_hash != run.declaration_hash &&
        "the manifest proves declaration #{short(manifest.declaration_hash)}, not " <>
          short(run.declaration_hash)
    ]
  end

  defp commits(manifest, run) do
    deployed = Application.get_env(:ash_enterprise, :deployment_commit)

    [
      manifest.commit != run.commit &&
        "the manifest is of commit #{short(manifest.commit)}, but the run began on " <>
          short(run.commit),
      run.commit != deployed &&
        "the run began on commit #{short(run.commit)}, but this deployment now runs " <>
          short(deployed)
    ]
  end

  # The verdict is this deployment's. It proves every step from what it recorded
  # (`OperatedProof`); the runner's verdict only ever adds a failure, and says whether a
  # walk that left part of the journey unrecorded stopped (errored) or not.
  defp proven(manifest, journey, run, now) do
    manifest = %{
      manifest
      | started_at: run.begun_at,
        finished_at: now,
        retries: max(manifest.retries, attempts_before(run))
    }

    proving = %{
      tenant: run.organization_id,
      begun_at: run.begun_at,
      finished_at: now,
      bindings: bindings(run),
      personas: run.personas
    }

    case {OperatedProof.prove(journey, proving), manifest.status} do
      {{:error, :unprovable, problems}, _status} ->
        {:refused,
         ["this deployment cannot prove the journey: " | OperatedProof.reasons(problems)]}

      {{:error, :incomplete, problems}, :errored} ->
        errored(manifest, OperatedProof.reasons(problems))

      {{:error, _kind, problems}, _status} ->
        {:ok, failed(manifest, problems), %{}}

      {{:ok, _found}, :errored} ->
        errored(manifest, [])

      {{:ok, _found}, :failed} ->
        {:ok, manifest, %{}}

      {{:ok, %{proof: proof, tasks: tasks}}, :passed} ->
        correlations = Map.new(proof)

        steps =
          Enum.map(manifest.steps, fn step ->
            %{
              step
              | correlation_id: Map.get(correlations, step.name, step.correlation_id),
                tasks: Map.get(tasks, step.name, step.tasks)
            }
          end)

        {:ok, %{manifest | steps: steps}, %{proof: correlations}}
    end
  end

  # An errored run reached no verdict: nothing is recorded.
  defp errored(manifest, unseen) do
    errors = for step <- manifest.steps, step.error, do: "step #{step.name}: #{step.error}"

    {:errored, ["the run errored, so it reached no verdict" | errors ++ unseen],
     %{run_id: manifest.run_id}}
  end

  # What this deployment could not prove fails the run, at the steps it names, with its
  # reasons, whatever the runner said of them.
  defp failed(manifest, problems) do
    reasons = Enum.group_by(problems, & &1.step, & &1.reason)

    steps =
      Enum.map(manifest.steps, fn step ->
        case Map.fetch(reasons, step.name) do
          {:ok, step_reasons} ->
            %{step | status: :failed, error: "this deployment: " <> Enum.join(step_reasons, "; ")}

          :error ->
            step
        end
      end)

    %{manifest | status: :failed, steps: steps}
  end

  # The runs of the same journey and locale begun earlier the same day (UTC), on this
  # deployment's clock: a run after one of them is a retry, whatever its runner counted.
  defp attempts_before(run) do
    day = DateTime.new!(DateTime.to_date(run.begun_at), ~T[00:00:00], "Etc/UTC")

    OperatedRun
    |> Ash.Query.filter(
      journey == ^run.journey and locale == ^run.locale and id != ^run.id and
        begun_at >= ^day and begun_at < ^run.begun_at
    )
    |> Ash.count!(tenant: run.organization_id, authorize?: false)
  end

  defp record(manifest, journey, run, now, details) do
    # The proof keeps the declared order of the steps it proves.
    proof =
      for step <- manifest.steps,
          id <- [Map.get(details[:proof] || %{}, step.name)],
          id != nil,
          do: {step.name, id}

    opts =
      [organization_id: run.organization_id, now: now] ++
        if(manifest.status == :passed, do: [proof: proof], else: [])

    case EvidenceSink.record(manifest, journey.ir, opts) do
      :ok ->
        {manifest.status, failure_reasons(manifest),
         Map.merge(details, %{run_id: manifest.run_id})}

      {:error, {:not_evidence, reasons}} ->
        {:refused, reasons, Map.merge(details, %{run_id: manifest.run_id})}

      {:error, error} ->
        {:error, "the run could not be recorded: #{inspect(error)}"}
    end
  end

  defp failure_reasons(%Manifest{status: :failed, steps: steps}),
    do: for(%{status: :failed, error: error} = step <- steps, do: "step #{step.name}: #{error}")

  defp failure_reasons(_manifest), do: []

  defp bindings(run) do
    Map.new(run.bindings, fn {binding, id} ->
      {binding, Ash.get!(User, id, authorize?: false)}
    end)
  end

  defp short(nil), do: "(none)"
  defp short(value), do: String.slice(to_string(value), 0, 12)
end
