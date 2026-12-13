defmodule AshEnterprise.Planning.PersonalWeek do
  @moduledoc """
  The `planning.personal_week` model (ADR 0062) on the package loop (`AshPlanning.Loop`): a
  person's open tasks placed into the working hours of one week, around their meetings.

  The loop owns what every model shares (the pinned definitions, the snapshot envelope and
  its digest, the outcome axes, the two verdicts, the one fence and the settlement of a
  refused apply). This module is what is this model's own, the `AshPlanning.Model` callbacks.

  ## Model files are data

  The MiniZinc model, its checker and the independent validator are not compiled in: each
  published `AshEnterprise.Planning.ModelVersion` names its own files, under
  `planning_model_dir` (`<key>/<key>.mzn`, `<key>/<key>.mzc.mzn`, `<key>/validator.ex`), with
  their hashes pinned on the version. So this model implements `definition/1`, the definition
  of one published version, and serves every version published for it.

  ## Inputs (`build/4` and `current_inputs/2`)

  Every input is the requester's own, in the run's tenant:

    * **tasks** (`:task`): their `Canonical.Task` rows in status `:open`, unscheduled. A task
      with no estimate is `:unresolved`, one with a non-positive estimate `:invalid`.
    * **pinned tasks** (`:pinned_task`): open tasks already scheduled inside the horizon. An
      earlier applied plan stands: replanning moves only what is unplaced. A task scheduled
      outside the horizon is not an input.
    * **meetings** (`:calendar_event`): their `Canonical.CalendarEvent` rows overlapping the
      horizon and not cancelled, read as of the knowledge cutoff (the calendar is temporal). A
      confirmed event is mandatory (priority 3) when it overlaps its weekday's working window;
      a tentative one is optional (priority 1).
    * **requirements**: the tenant's `canonical_planning.requirements` decision, evaluated once
      per weekday. It is a definition, pinned into the snapshot by key, version and content
      hash (`build/4`'s `:definitions`); a binding that pins another version or hash fails
      preparation with `definition_drift`. An operational run records each evaluation
      (`AshEnterprise.Decisions.Evaluation`); a scenario run records none, since nothing live
      was decided.

  The horizon is the UTC ISO week containing the knowledge cutoff. Each input records
  `(resource, id, version_number)` and a content hash, never a value. `current_inputs/2` reads
  the same rows as they are now, built the same way. In the apply's transaction each row is read
  `FOR SHARE`: a concurrent edit that has not committed waits for that transaction, and one that
  committed first is seen by the fence. A preview has no transaction to hold them in, writes
  nothing, and only reads them.

  ## The payload

  `body` is the lowered problem (`AshEnterprise.Planning.Lowering.lower/1`): the model's
  parameters and `"ids"`, as the published validators read it, plus `"data"`, the parameters
  the solver is handed (`Lowering.solver_data/1`).

  ## Apply and preview

  `edits/3` computes what an apply writes, and `apply_plan/3` writes exactly those edits:
  each scheduled task assignment `Canonical.Task.schedule_mine/4`, each assignment that
  leaves a scheduled task unscheduled `unschedule_mine/2`, all as the approving person in the
  apply's transaction. Meetings write nothing: a meeting is a fact the plan respected. Each
  write carries the plan's stamp (`stamp/2`): the candidate, the snapshot digest and the
  execution context, which `Canonical.Task` records on the row.
  """

  @behaviour AshPlanning.Model

  require Ash.Query

  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Canonical.{CalendarEvent, Task}
  alias AshEnterprise.Decisions
  alias AshEnterprise.Planning.{Lowering, Run}
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Repo
  alias AshOpenLineage.Snapshot.{CanonicalJSON, Definition, Input}

  @decision_key "canonical_planning.requirements"
  @purpose "planning.personal_week"
  @contexts %{operational: :live, scenario: :scenario}

  @doc "The key the requirements decision is published under."
  @spec decision_key() :: String.t()
  def decision_key, do: @decision_key

  @doc "The purpose this model plans for."
  @spec purpose() :: String.t()
  def purpose, do: @purpose

  # ── definition ─────────────────────────────────────────────────────────────

  @impl true
  def definition(%{key: key} = version) when is_binary(key) do
    dir = Application.get_env(:ash_enterprise, :planning_model_dir) || ""

    {:ok,
     %{
       key: key,
       purpose: @purpose,
       purpose_atom: :"planning.personal_week",
       model_path: Path.join([dir, key, key <> ".mzn"]),
       checker_path: Path.join([dir, key, key <> ".mzc.mzn"]),
       model_sha256: version.model_sha256,
       checker_sha256: version.checker_sha256,
       validator: Module.concat([version.validator_module]),
       validator_sha256: version.validator_sha256,
       decision_key: @decision_key,
       capabilities: Map.get(version, :capabilities) || [],
       backend_profile: Map.get(version, :backend_profile) || %{}
     }}
  end

  def definition(_version), do: :error

  @impl true
  def scope(_opts), do: %{}

  # ── build ──────────────────────────────────────────────────────────────────

  @impl true
  def build(run, _opts, cutoff, definitions) do
    week_start = Lowering.week_start(cutoff)

    with :ok <- purpose(%{run | knowledge_cutoff: cutoff}),
         {:ok, requirements, decision} <- requirements(run, definitions),
         {:ok, reads} <- read(run.organization_id, run.requested_actor_id, week_start, cutoff) do
      classified = classify(reads, week_start, requirements)

      {:ok,
       %{
         effective_at: week_start,
         inputs: classified.inputs,
         reasons: classified.reasons,
         body: body(classified, week_start, cutoff, requirements),
         stats: classified.stats,
         definitions: [
           %Definition{
             kind: :dmn,
             key: decision.key,
             version: to_string(decision.version),
             content_hash: decision.content_hash
           }
         ]
       }}
    end
  end

  # Only a run whose binding plans this purpose is prepared with this model.
  defp purpose(run) do
    with {:ok, %{selector: selector}} <- Run.resolve_binding(run),
         {:ok, %{"purpose" => @purpose}} <- Jason.decode(selector) do
      :ok
    else
      _ -> {:error, :unsupported_purpose}
    end
  end

  # Nothing to lower when an input is unresolved: the run needs input, and the loop writes no
  # problem.
  defp body(%{inputs: inputs} = classified, week_start, cutoff, requirements) do
    if Enum.all?(inputs, &(&1.status == :value)) do
      lowering = %{
        week_start: week_start,
        cutoff: cutoff,
        tasks: classified.tasks,
        meetings: classified.meetings,
        pins: classified.pins,
        requirements: requirements
      }

      case Lowering.lower(lowering) do
        {:ok, lowered} -> Map.put(lowered, "data", Lowering.solver_data(lowered))
        {:error, _reason} -> nil
      end
    end
  end

  # Resolves the tenant's decision, refuses drift from what the binding pinned, and evaluates
  # the resolved definition once per weekday.
  defp requirements(%{organization_id: tenant} = run, definitions) do
    with {:ok, definition} <- resolve_decision(tenant),
         :ok <- check_pin(definitions, definition) do
      Enum.reduce_while(Lowering.weekdays(), {:ok, %{}, definition}, fn weekday, acc ->
        evaluate_weekday(weekday, acc, definition, run)
      end)
    end
  end

  defp resolve_decision(tenant) do
    case Resolver.resolve(:decision, @decision_key, tenant) do
      {:ok, definition} -> {:ok, definition}
      _ -> {:error, :decision_unavailable}
    end
  end

  # An evaluation is recorded as a decision the organization made, and its row has no world to
  # say otherwise. So a scenario's are not recorded: its snapshot pins the definition.
  defp evaluate_weekday(weekday, {:ok, acc, resolved}, definition, run) do
    case Decisions.evaluate(@decision_key, %{"weekday" => weekday},
           tenant: run.organization_id,
           pinned: definition.id,
           record: run.world == :operational
         ) do
      {:ok, %{outputs: outputs}} ->
        {:cont, {:ok, Map.put(acc, weekday, requirement(outputs)), resolved}}

      {:error, _} ->
        {:halt, {:error, :decision_failed}}
    end
  end

  defp check_pin(definitions, decision) do
    case Enum.find(definitions, &(&1.kind == :dmn and &1.key == @decision_key)) do
      nil ->
        :ok

      %Definition{version: version, content_hash: hash} ->
        if version == to_string(decision.version) and hash == decision.content_hash,
          do: :ok,
          else: {:error, :definition_drift}
    end
  end

  # A single-output decision may promote its value or key it by output name.
  defp requirement(%{} = outputs) do
    case Enum.find(Map.values(outputs), &is_map/1) do
      %{} = inner when not is_map_key(outputs, "workStartMinute") -> requirement(inner)
      _ -> Map.new(outputs, fn {key, value} -> {to_string(key), to_int(value)} end)
    end
  end

  defp requirement(_other), do: %{}

  defp to_int(%Decimal{} = d), do: d |> Decimal.round(0) |> Decimal.to_integer()
  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: round(n)
  defp to_int(other), do: other

  # ── reads ──────────────────────────────────────────────────────────────────

  # The requester's open tasks and the meetings overlapping the horizon (as of `as_of`, or now
  # when nil). Read as the system on the requester's own rows: the snapshot's scope is the
  # requester's week.
  defp read(tenant, owner, week_start, as_of, hold \\ nil) do
    horizon_end = DateTime.add(week_start, 7 * 86_400, :second)
    opts = [tenant: tenant, authorize?: false]

    event_opts = if as_of, do: Keyword.put(opts, :as_of, as_of), else: opts

    with {:ok, tasks} <- owner |> tasks_query() |> hold(hold, tenant) |> Ash.read(opts),
         {:ok, events} <-
           owner
           |> events_query(week_start, horizon_end)
           |> hold(hold, tenant)
           |> Ash.read(event_opts) do
      {:ok, %{tasks: tasks, events: events, horizon_end: horizon_end}}
    else
      {:error, _} -> {:error, :read_failed}
    end
  end

  defp tasks_query(owner) do
    Task
    |> Ash.Query.filter(owner_id == ^owner and owner_type == :user and status == :open)
    |> Ash.Query.select([
      :id,
      :version_number,
      :estimated_minutes,
      :due_at,
      :scheduled_start_at,
      :scheduled_end_at,
      :status
    ])
  end

  defp events_query(owner, from, until) do
    CalendarEvent
    |> Ash.Query.filter(
      owner_id == ^owner and owner_type == :user and status != :cancelled and
        starts_at < ^until and ends_at > ^from
    )
    |> Ash.Query.select([:id, :version_number, :starts_at, :ends_at, :status])
  end

  defp hold(query, nil, _tenant), do: query
  defp hold(query, :held, tenant), do: LockOrder.lock_rows(query, "FOR SHARE", tenant)

  defp classify(%{tasks: rows, events: events, horizon_end: horizon_end}, week_start, reqs) do
    {pinned, free} =
      rows
      |> Enum.reject(&scheduled_outside?(&1, week_start, horizon_end))
      |> Enum.split_with(&scheduled?/1)

    {plannable, unresolved} = Enum.split_with(free, &valid_estimate?/1)

    inputs =
      Enum.map(plannable, &input(&1, :task, :value, task_hash(&1))) ++
        Enum.map(unresolved, &input(&1, :task, estimate_status(&1), nil)) ++
        Enum.map(pinned, &input(&1, :pinned_task, :value, task_hash(&1))) ++
        Enum.map(events, &input(&1, :calendar_event, :value, event_hash(&1)))

    %{
      inputs: inputs,
      reasons: Map.new(unresolved, &{&1.id, reason_code(estimate_status(&1))}),
      tasks:
        Enum.map(
          plannable,
          &%{id: &1.id, duration_minutes: &1.estimated_minutes, due_at: &1.due_at}
        ),
      pins:
        Enum.map(
          pinned,
          &%{id: &1.id, starts_at: &1.scheduled_start_at, ends_at: &1.scheduled_end_at}
        ),
      meetings: Enum.map(events, &meeting(&1, reqs)),
      stats: %{
        "tasks" => length(plannable),
        "unresolved" => length(unresolved),
        "pinned" => length(pinned),
        "meetings" => length(events)
      }
    }
  end

  defp meeting(event, requirements) do
    confirmed? = event.status == :confirmed

    %{
      id: event.id,
      starts_at: event.starts_at,
      ends_at: event.ends_at,
      # A confirmed event is a work commitment only when it overlaps the working window its
      # weekday gets from the requirements decision: a hard mandatory outside it (an all-day
      # weekend event) made every real-calendar week unsatisfiable.
      mandatory?: confirmed? and working_event?(event, requirements),
      priority: if(confirmed?, do: 3, else: 1)
    }
  end

  @doc false
  # A confirmed event binds the schedule only when it overlaps the working window its weekday
  # gets from the requirements decision (UTC).
  def working_event?(%{starts_at: starts_at, ends_at: ends_at}, requirements) do
    weekday = Lowering.weekdays() |> Enum.at(Date.day_of_week(DateTime.to_date(starts_at)) - 1)
    day = Map.get(requirements, weekday) || %{}
    start_minute = day["workStartMinute"]
    end_minute = day["workEndMinute"]

    if is_integer(start_minute) and is_integer(end_minute) and start_minute < end_minute do
      date = DateTime.to_date(starts_at)
      window_start = DateTime.new!(date, Time.add(~T[00:00:00], start_minute * 60), "Etc/UTC")
      window_end = DateTime.new!(date, Time.add(~T[00:00:00], end_minute * 60), "Etc/UTC")

      DateTime.compare(starts_at, window_end) == :lt and
        DateTime.compare(window_start, ends_at) == :lt
    else
      false
    end
  end

  defp scheduled?(%{scheduled_start_at: s, scheduled_end_at: e}),
    do: not is_nil(s) and not is_nil(e)

  defp scheduled_outside?(row, from, until) do
    scheduled?(row) and
      (DateTime.compare(row.scheduled_end_at, from) != :gt or
         DateTime.compare(row.scheduled_start_at, until) != :lt)
  end

  defp valid_estimate?(%{estimated_minutes: m}), do: is_integer(m) and m > 0

  defp estimate_status(%{estimated_minutes: nil}), do: :unresolved
  defp estimate_status(_row), do: :invalid

  defp reason_code(:unresolved), do: "missing_estimate"
  defp reason_code(:invalid), do: "invalid_estimate"

  defp input(row, role, status, content_hash) do
    resource = if role == :calendar_event, do: CalendarEvent, else: Task

    %Input{
      key: row.id,
      role: role,
      status: status,
      source: %{resource: inspect(resource), id: row.id, version_number: row.version_number},
      content_hash: content_hash
    }
  end

  defp task_hash(row) do
    hash(%{
      estimated_minutes: row.estimated_minutes,
      due_at: row.due_at,
      scheduled_start_at: row.scheduled_start_at,
      scheduled_end_at: row.scheduled_end_at,
      status: row.status
    })
  end

  defp event_hash(row),
    do: hash(%{starts_at: row.starts_at, ends_at: row.ends_at, status: row.status})

  defp hash(term),
    do: :crypto.hash(:sha256, CanonicalJSON.encode!(term)) |> Base.encode16(case: :lower)

  # ── check ──────────────────────────────────────────────────────────────────

  @impl true
  def decode(payload, answer), do: Lowering.assignments(payload, answer)

  @impl true
  def summarize(assignments, _payload, _candidate), do: assignments

  @impl true
  def obligations(assignments) do
    Enum.flat_map(assignments, fn
      %{"kind" => "task", "scheduled" => false, "id" => id} ->
        [%{"id" => id, "kind" => "task", "reason" => "unscheduled"}]

      %{"kind" => "meeting", "attended" => false, "id" => id} ->
        [%{"id" => id, "kind" => "meeting", "reason" => "declined"}]

      _ ->
        []
    end)
  end

  @doc """
  The independent verdict: the validator the snapshot pins (its `:validator` definition),
  called as `validate(problem_payload, %{"assignments" => assignments})`. The module must
  already be loaded from the version's validator file (`AshEnterprise.Planning.CheckPipeline`
  loads it after verifying its hash); an unloaded or unpinned validator raises, which the loop
  records as `:validator_failed`.
  """
  @impl true
  def validate(payload, assignments) do
    validator = pinned_validator!(payload)

    case validator.validate(payload, %{"assignments" => assignments}) do
      :ok -> :ok
      {:error, [_ | _] = violations} -> {:error, Enum.map(violations, &violation/1)}
    end
  end

  defp pinned_validator!(payload) do
    with definitions when is_list(definitions) <- get_in(payload, ["snapshot", "definitions"]),
         %{"key" => name} <- Enum.find(definitions, &(&1["kind"] == "validator")),
         module = Module.concat([name]),
         true <- Code.ensure_loaded?(module) and function_exported?(module, :validate, 2) do
      module
    else
      _ -> raise ArgumentError, "the pinned validator is not loaded"
    end
  end

  defp violation(%{code: code} = v) when is_atom(code),
    do: %{code: code, subject: Map.get(v, :subject), detail: Map.get(v, :detail) || %{}}

  defp violation(%{"code" => code} = v) when is_binary(code),
    do: %{
      code: String.to_existing_atom(code),
      subject: v["subject"],
      detail: v["detail"] || %{}
    }

  # ── fence, apply and preview ───────────────────────────────────────────────

  @impl true
  def current_inputs(payload, context) do
    with {:ok, snapshot} <- AshPlanning.Snapshot.from_payload(payload),
         {:ok, reads} <-
           read(
             context.tenant,
             snapshot.authority.actor_id,
             snapshot.effective_at,
             nil,
             if(Repo.in_transaction?(), do: :held)
           ) do
      {:ok, classify(reads, snapshot.effective_at, %{}).inputs}
    end
  end

  @impl true
  def edits(candidate, payload, context) do
    with {:ok, writes} <- writes(candidate, payload, context) do
      {:ok, Enum.map(writes, &edit/1)}
    end
  end

  @impl true
  def apply_plan(candidate, payload, context) do
    with {:ok, writes} <- writes(candidate, payload, context) do
      stamp = stamp(candidate, payload)
      opts = [actor: context.actor, tenant: context.tenant, context: %{planning_apply: stamp}]

      Enum.reduce_while(
        writes,
        {:ok, %{"scheduled" => 0, "unscheduled" => 0}},
        &write(&1, &2, opts)
      )
    end
  end

  defp write(write, {:ok, counts}, opts) do
    case write(write, opts) do
      {:ok, _task} -> {:cont, {:ok, Map.update!(counts, count_key(write), &(&1 + 1))}}
      {:error, error} -> {:halt, {:error, {:refused, error}}}
    end
  end

  @doc """
  The stamp an applied write carries: the candidate, the digest of the snapshot it was
  planned from, and the execution context its world maps to (`:live` for an operational plan).
  """
  @spec stamp(map(), map()) :: map()
  def stamp(candidate, payload) do
    %{
      candidate_id: candidate.id,
      snapshot_digest: get_in(payload, ["snapshot", "digest"]),
      execution_context: Map.fetch!(@contexts, candidate.world)
    }
  end

  defp count_key(%{action: :schedule}), do: "scheduled"
  defp count_key(%{action: :unschedule}), do: "unscheduled"

  defp write(%{action: :schedule, task: task, starts_at: starts_at, ends_at: ends_at}, opts),
    do: Task.schedule_mine(task.id, starts_at, ends_at, opts)

  defp write(%{action: :unschedule, task: task}, opts), do: Task.unschedule_mine(task.id, opts)

  # What the candidate writes, against the tasks as they are now (read as the context's actor):
  # a scheduled assignment places its task; an unscheduled one clears a task that is scheduled.
  defp writes(candidate, payload, context) do
    with {:ok, assignments} <- assignments(candidate, context.tenant),
         {:ok, snapshot} <- AshPlanning.Snapshot.from_payload(payload),
         {:ok, tasks} <- tasks_now(assignments, context) do
      assignments
      |> Enum.filter(&(&1["kind"] == "task"))
      |> Enum.reduce_while({:ok, []}, &collect(&1, &2, tasks, payload, snapshot))
      |> then(fn
        {:ok, writes} -> {:ok, Enum.reverse(writes)}
        error -> error
      end)
    end
  end

  defp collect(assignment, {:ok, acc}, tasks, payload, snapshot) do
    case planned(assignment, Map.get(tasks, assignment["id"]), payload, snapshot) do
      {:ok, nil} -> {:cont, {:ok, acc}}
      {:ok, write} -> {:cont, {:ok, [write | acc]}}
      {:error, reason} -> {:halt, {:error, reason}}
    end
  end

  defp assignments(candidate, tenant) do
    with {:ok, binary} <-
           AshEnterprise.Planning.SnapshotBuilder.unseal(candidate, :assignments, tenant),
         {:ok, list} when is_list(list) <- Jason.decode(binary, floats: :decimals) do
      {:ok, list}
    else
      {:ok, _} -> {:error, :assignments_unreadable}
      {:error, %Jason.DecodeError{}} -> {:error, :assignments_unreadable}
      {:error, reason} -> {:error, reason}
    end
  end

  defp tasks_now(assignments, context) do
    ids = for %{"kind" => "task", "id" => id} <- assignments, do: id

    Task
    |> Ash.Query.filter(id in ^ids)
    |> Ash.read(actor: context.actor, tenant: context.tenant)
    |> case do
      {:ok, tasks} -> {:ok, Map.new(tasks, &{&1.id, &1})}
      {:error, error} -> {:error, error}
    end
  end

  defp planned(%{"id" => id, "scheduled" => true, "start_slot" => slot}, task, payload, snapshot)
       when is_integer(slot) do
    index = Enum.find_index(payload["ids"]["tasks"], &(&1 == id))
    slots = index && Enum.at(payload["t_dur"], index)

    cond do
      not is_integer(slots) -> {:error, {:refused, :unknown_task}}
      is_nil(task) -> {:error, {:refused, :task_unavailable}}
      true -> {:ok, schedule(task, snapshot.effective_at, slot, slots)}
    end
  end

  defp planned(%{"scheduled" => false}, %Task{scheduled_start_at: %DateTime{}} = task, _, _),
    do: {:ok, %{action: :unschedule, task: task}}

  defp planned(%{"scheduled" => false}, _task, _payload, _snapshot), do: {:ok, nil}
  defp planned(_assignment, _task, _payload, _snapshot), do: {:error, {:refused, :bad_assignment}}

  defp schedule(task, week_start, slot, slots) do
    starts_at = Lowering.slot_to_datetime(week_start, slot)
    ends_at = DateTime.add(starts_at, slots * Lowering.slot_minutes() * 60, :second)
    %{action: :schedule, task: task, starts_at: starts_at, ends_at: ends_at}
  end

  defp edit(%{action: :schedule, task: task, starts_at: starts_at, ends_at: ends_at}) do
    %{
      resource: Task,
      record_id: task.id,
      action_type: :update,
      action: :schedule,
      changes:
        changed(
          scheduled_start_at: {task.scheduled_start_at, starts_at},
          scheduled_end_at: {task.scheduled_end_at, ends_at}
        )
    }
  end

  defp edit(%{action: :unschedule, task: task}) do
    %{
      resource: Task,
      record_id: task.id,
      action_type: :update,
      action: :unschedule,
      changes:
        changed(
          scheduled_start_at: {task.scheduled_start_at, nil},
          scheduled_end_at: {task.scheduled_end_at, nil}
        )
    }
  end

  defp changed(changes), do: Enum.reject(changes, fn {_field, {old, new}} -> old == new end)
end
