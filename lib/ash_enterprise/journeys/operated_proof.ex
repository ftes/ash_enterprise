defmodule AshEnterprise.Journeys.OperatedProof do
  @moduledoc """
  What a deployment proves of an operated run of a journey, from what it recorded itself:
  every step, by the audit rows its persona's requests wrote, and each process task and
  record a step expects, by where they stand now. Nothing the runner reports is read here:
  the run's window, its tenant and its personas are the deployment's own
  (`AshEnterprise.Journeys.OperatedRun`).

  ## Each step

  A step is proven by the rows of the central audit log (`AshEnterprise.Audit.EventLog`)
  written between the run's begin and finish, in one of three ways, and a step none of them
  fits is refused (`:unprovable`):

    * **A step that acts** performs a row action (`row_action`): the surface's A2UI manifest
      names the resource and Ash action it runs, and the binding it is `on:` names the
      record. It is proven by the rows that record that action of that resource, about that
      record, written by the step's persona (the account the run bound to it). Rows of it
      written by anyone else in the window refuse the step: the persona's act is not the
      only one on that record. The persona's rows must carry one correlation id: a step is
      one operation.
    * **A step that expects its persona to land on sign in** (`expect lands_on: :sign_in`)
      is proven by a request of the persona that the sign-in doors refused because its
      session had ended (`AshEnterprise.Security.AuthenticationEvent`, door `:session`):
      the deployment saw the persona come back and turned them away.
    * **The persona's first step that acts on nothing** (it opens a surface, looks,
      expects where it lands) is proven by the persona's admission at a sign-in door
      (`AshEnterprise.Security.AuthenticationEvent`, outcome `:signed_in`): the runner
      signs each persona in through a real door before its first step. A later step of the
      same persona that acts on nothing writes nothing this deployment could tell from the
      first, so it is `:unprovable`.

  The steps' rows must come in the declared order: each step's rows after the rows of the
  step before it. An admission is the exception, as the runner signs every persona in
  before the first step: it only has to come before the rows of every step declared after
  it.

  A step that submits a form is not proven here yet, and is `:unprovable`, as is a row
  action the surface does not declare or one on a binding the run did not bind.

  The proof is `[{step, correlation_id}]`, in the declared order, one entry per step: what
  `AshJourneys.Approval.steps_problems/4` takes as `proof:`. Two steps with one correlation
  id are refused there.

  ## Process tasks and records

  A step's `expect task:` is proven by where the process stands at finish
  (`AshEnterprise.Journeys.ProcessTasks`): the instance about the bound record, started in
  the run's window, with the task in the declared state. The deployment runs its tenant's
  trigger sweep first (`AshEnterprise.Journeys.ProcessTasks.sweep!/1`), the job its cron runs
  every minute, so a process the step's action asked for has started. What it finds is what
  the manifest's `tasks` record. A step's `expect record:` is proven by reading the bound
  record at finish.

  A deployment advances its processes through Oban, after the start commits, so the finish
  first lets them get where they are going (`settle/3`, outside its transaction): it sweeps
  and waits, up to a deadline, while an expected task's process is still moving towards it.
  `prove/2` then judges once, from what is there; settling never judges anything.

  ## What it could not prove, and how

  Each problem names its step and is one of three kinds, and `prove/2` answers with the
  gravest one there is:

    * `:unprovable`: the journey asks for something this deployment cannot prove (a form
      submit, a step that writes nothing, a binding or persona the run has not got). No
      walk of it can be judged here.
    * `:contradicted`: what the deployment recorded says the journey did not hold: another
      actor's rows, rows of two operations or out of order, or a task or record that is
      not as expected although the step that should have caused it is proven.
    * `:incomplete`: something a step does left no row at all (no audit row, no
      admission, no refused session), and nothing recorded contradicts the journey: what a
      walk that stopped part of the way leaves behind.
  """

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Journeys.ProcessTasks
  alias AshEnterprise.Security.AuthenticationEvent

  @typedoc """
  The run as the deployment holds it: its tenant, its window on the deployment's clock, the
  record each binding names (each with its `id`) and the account of each persona.
  """
  @type run :: %{
          tenant: Ash.UUID.t(),
          begun_at: DateTime.t(),
          finished_at: DateTime.t(),
          bindings: %{String.t() => map()},
          personas: %{String.t() => Ash.UUID.t()}
        }

  @typedoc "What the deployment found: the proof, and the tasks each step's manifest records."
  @type found :: %{
          proof: [{String.t(), String.t()}],
          tasks: %{String.t() => [map()]}
        }

  @typedoc "How grave what it could not prove is (see the moduledoc)."
  @type kind :: :unprovable | :contradicted | :incomplete

  @typedoc "One thing it could not prove, about one step."
  @type problem :: %{step: String.t(), kind: kind(), reason: String.t()}

  @kinds [:unprovable, :contradicted, :incomplete]

  @doc """
  Proves `journey` (`%{module: module, ir: ir}`, as `AshJourneys.Lock.declared/1` gives it)
  over `run`. `{:ok, found}`, or `{:error, kind, problems}` naming every step it could not
  prove, with the gravest kind among them.
  """
  @spec prove(%{module: module(), ir: map()}, run()) ::
          {:ok, found()} | {:error, kind(), [problem()]}
  def prove(%{module: module, ir: ir}, run) do
    registry = AshJourneys.Info.surface_registry(module)
    firsts = first_steps(ir)

    {proven, problems} =
      Enum.reduce(ir["steps"], {[], []}, fn step, {proven, problems} ->
        case prove_step(step, registry, run, step["name"] in firsts) do
          {:ok, entry} -> {proven ++ [entry], problems}
          {:error, step_problems} -> {proven, problems ++ step_problems}
        end
      end)

    acted = MapSet.new(proven, & &1.step)
    {tasks, task_problems} = tasks(ir, run, acted)

    case problems ++ order(proven) ++ task_problems ++ records(ir, run, acted) do
      [] ->
        {:ok, %{proof: Enum.map(proven, &{&1.step, &1.correlation_id}), tasks: tasks}}

      problems ->
        {:error, Enum.find(@kinds, &Enum.any?(problems, fn p -> p.kind == &1 end)), problems}
    end
  end

  @doc """
  Runs the tenant's trigger sweep and waits, until `deadline` (a
  `System.monotonic_time(:millisecond)` instant), for the process of each task `journey`
  expects to stop moving towards it (`AshEnterprise.Journeys.ProcessTasks.await/4`). Run it
  outside any transaction, so the sweep's starts commit and the engine's jobs can run. Proves
  nothing: `prove/2` judges what is there afterwards. `run` needs its `tenant`, `begun_at` and
  `bindings`. Answers `:ok`.
  """
  @spec settle(%{ir: map()}, map(), integer()) :: :ok
  def settle(%{ir: ir}, run, deadline) do
    case expected_tasks(ir) do
      [] ->
        :ok

      expected ->
        ProcessTasks.sweep!(run.tenant)

        for {_step, %{"process" => process, "task" => task, "subject" => subject}} <- expected,
            {:ok, record} <- [binding(run, subject)],
            do: ProcessTasks.await(process, task, record, since: run.begun_at, deadline: deadline)

        :ok
    end
  end

  @doc "The reasons of `problems`, as text."
  @spec reasons([problem()]) :: [String.t()]
  def reasons(problems), do: Enum.map(problems, & &1.reason)

  defp problem(step, kind, reason), do: %{step: step, kind: kind, reason: reason}

  # The first step of each persona.
  defp first_steps(ir) do
    ir["steps"]
    |> Enum.uniq_by(& &1["as"])
    |> Enum.map(& &1["name"])
  end

  # --- What a step does -------------------------------------------------------------

  defp prove_step(step, registry, run, first?) do
    name = step["name"]

    with {:ok, persona} <- persona(step, run),
         {:ok, acts} <- acts(step, registry, run) do
      cond do
        acts != [] ->
          rows(step, acts, run, persona)

        signed_out?(step) ->
          door(step, persona, run, :refused)

        first? ->
          door(step, persona, run, :signed_in)

        true ->
          {:error,
           [
             problem(
               name,
               :unprovable,
               "step #{name} acts on nothing this deployment records, and is not its " <>
                 "persona's first step, which its sign-in proves"
             )
           ]}
      end
    end
  end

  defp persona(step, run) do
    case Map.get(run.personas, step["as"]) do
      persona when is_binary(persona) ->
        {:ok, persona}

      _none ->
        {:error,
         [
           problem(
             step["name"],
             :unprovable,
             "step #{step["name"]}: its persona #{step["as"]} is bound to no account"
           )
         ]}
    end
  end

  defp signed_out?(step),
    do: Enum.any?(step["body"], &(&1["type"] == "expect" and &1["lands_on"] == "sign_in"))

  defp acts(step, registry, run) do
    step["body"]
    |> Enum.filter(&(&1["type"] in ["row_action", "submit"]))
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, acc} ->
      case act(entry, step, registry, run) do
        {:ok, act} ->
          {:cont, {:ok, acc ++ [act]}}

        {:error, reason} ->
          {:halt,
           {:error, [problem(step["name"], :unprovable, "step #{step["name"]} #{reason}")]}}
      end
    end)
  end

  defp act(%{"type" => "submit", "form" => form}, _step, _registry, _run),
    do:
      {:error,
       "submits form #{form}, and the deployment does not prove a form submit of an " <>
         "operated run yet"}

  defp act(
         %{"type" => "row_action", "id" => id, "on" => on, "surface" => surface},
         step,
         registry,
         run
       ) do
    with {:ok, action} <- row_action(registry, surface || step["surface"], id),
         {:ok, record} <- binding(run, on) do
      {:ok, %{resource: action.resource, action: action.ash_action, record_id: record.id, on: on}}
    end
  end

  defp row_action(registry, surface, id) do
    surface = if is_binary(surface), do: String.to_existing_atom(surface), else: surface

    case registry.surface(surface) do
      %{ui: ui} when ui != nil ->
        case Enum.find(AshA2ui.Manifest.for_surface(ui, []).row_actions, &(&1.id == id)) do
          nil -> {:error, "acts with row action #{id}, which surface #{surface} does not declare"}
          action -> {:ok, action}
        end

      _other ->
        {:error, "acts on surface #{surface}, which is not an A2UI surface"}
    end
  end

  defp binding(run, on) do
    case Map.fetch(run.bindings, on) do
      {:ok, %{id: _id} = record} -> {:ok, record}
      _other -> {:error, "acts on #{on}, which the run did not bind"}
    end
  end

  # --- The audit rows of an act -----------------------------------------------------

  defp rows(step, acts, run, persona) do
    name = step["name"]
    found = Enum.map(acts, &{&1, events(&1, run)})
    own = for {_act, events} <- found, event <- events, event.user_id == persona, do: event
    correlations = own |> Enum.map(& &1.correlation_id) |> Enum.uniq()

    case missing(name, found) ++ foreign(step, found, persona) ++ correlation(name, correlations) do
      [] -> {:ok, entry(name, hd(correlations), own)}
      problems -> {:error, problems}
    end
  end

  defp entry(name, correlation_id, rows) do
    sequences = Enum.map(rows, & &1.sequence)

    %{
      step: name,
      correlation_id: correlation_id,
      from: Enum.min(sequences),
      to: Enum.max(sequences)
    }
  end

  defp missing(name, found) do
    for {act, []} <- found do
      problem(
        name,
        :incomplete,
        "step #{name} has no audit row of #{describe(act)} between the run's begin and finish"
      )
    end
  end

  defp foreign(step, found, persona) do
    for {act, events} <- found,
        others <- [Enum.reject(events, &(&1.user_id == persona))],
        others != [] do
      writers = others |> Enum.map(&(&1.user_id || "a system actor")) |> Enum.uniq()

      problem(
        step["name"],
        :contradicted,
        "step #{step["name"]}: #{describe(act)} was also written by " <>
          "#{Enum.join(writers, ", ")} during the run, not only by its persona #{step["as"]}"
      )
    end
  end

  defp correlation(_name, []), do: []
  defp correlation(_name, [id]) when is_binary(id), do: []

  defp correlation(name, [nil]),
    do: [
      problem(
        name,
        :contradicted,
        "step #{name}: its audit rows carry no correlation id, so they are no one operation"
      )
    ]

  defp correlation(name, ids),
    do: [
      problem(
        name,
        :contradicted,
        "step #{name}: its audit rows carry #{length(ids)} correlation ids " <>
          "(#{Enum.map_join(ids, ", ", &inspect/1)}); a step is one operation"
      )
    ]

  # The record is one the run bound, in the run's tenant, so its rows are the tenant's
  # whatever chain they sit in: a resource that is not tenant-scoped (a person) writes its
  # rows to the chain of no organization.
  defp events(act, run) do
    %{resource: resource, action: action, record_id: record_id} = act

    EventLog
    |> Ash.Query.filter(
      resource == ^resource and action == ^action and record_id == ^record_id and
        occurred_at >= ^run.begun_at and occurred_at <= ^run.finished_at
    )
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!(authorize?: false)
  end

  defp describe(act), do: "#{inspect(act.resource)}.#{act.action} on #{act.on} (#{act.record_id})"

  # --- The sign-in doors ------------------------------------------------------------

  # The persona's first admission at a door in the window, or the first request of theirs
  # the doors refused for an ended session; each is the audit row of its event.
  defp door(step, persona, run, outcome) do
    name = step["name"]

    case door_event(persona, run, outcome) do
      nil ->
        {:error, [problem(name, :incomplete, unseen(step, outcome))]}

      event ->
        rows =
          EventLog
          |> Ash.Query.filter(
            resource == ^AuthenticationEvent and action == :record and record_id == ^event.id
          )
          |> Ash.read!(authorize?: false)

        case {rows, correlation(name, rows |> Enum.map(& &1.correlation_id) |> Enum.uniq())} do
          {[], _problems} ->
            {:error,
             [
               problem(
                 name,
                 :contradicted,
                 "step #{name}: its sign-in event #{event.id} has no audit row"
               )
             ]}

          {rows, []} ->
            {:ok,
             name
             |> entry(hd(rows).correlation_id, rows)
             |> Map.put(:admission?, outcome == :signed_in)}

          {_rows, problems} ->
            {:error, problems}
        end
    end
  end

  defp door_event(persona, run, :signed_in) do
    AuthenticationEvent
    |> Ash.Query.filter(
      outcome == :signed_in and user_id == ^persona and occurred_at >= ^run.begun_at and
        occurred_at <= ^run.finished_at
    )
    |> first_event()
  end

  defp door_event(persona, run, :refused) do
    AuthenticationEvent
    |> Ash.Query.filter(
      door == :session and outcome == :refused and user_id == ^persona and
        occurred_at >= ^run.begun_at and occurred_at <= ^run.finished_at
    )
    |> first_event()
  end

  defp first_event(query) do
    query
    |> Ash.Query.sort(occurred_at: :asc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(authorize?: false)
  end

  defp unseen(step, :signed_in),
    do:
      "step #{step["name"]}: its persona #{step["as"]} was admitted at no sign-in door " <>
        "between the run's begin and finish"

  defp unseen(step, :refused),
    do:
      "step #{step["name"]}: no request of its persona #{step["as"]} was refused for an " <>
        "ended session between the run's begin and finish"

  # Each step's rows come after the rows of the step before it. An admission is the
  # exception: the runner signs every persona in before the first step, so an admission
  # only has to come before the rows of every step declared after it.
  defp order(proven) do
    walked(Enum.reject(proven, &Map.get(&1, :admission?, false))) ++ admitted(proven)
  end

  defp admitted(proven) do
    proven
    |> Enum.with_index()
    |> Enum.flat_map(fn {entry, index} ->
      later = proven |> Enum.drop(index + 1) |> Enum.reject(&Map.get(&1, :admission?, false))

      case {Map.get(entry, :admission?, false), Enum.find(later, &(&1.from <= entry.to))} do
        {true, %{} = before} ->
          [
            problem(
              entry.step,
              :contradicted,
              "step #{entry.step}'s sign-in (sequence #{entry.to}) was written after step " <>
                "#{before.step}'s audit rows (from sequence #{before.from}): the rows are " <>
                "out of the declared order"
            )
          ]

        _in_order ->
          []
      end
    end)
  end

  defp walked(proven) do
    proven
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.flat_map(fn [earlier, later] ->
      if later.from > earlier.to,
        do: [],
        else: [
          problem(
            later.step,
            :contradicted,
            "step #{later.step}'s audit rows (from sequence #{later.from}) were written " <>
              "before step #{earlier.step}'s (to sequence #{earlier.to}): the rows are out " <>
              "of the declared order"
          )
        ]
    end)
  end

  # --- Tasks and records ------------------------------------------------------------

  # A task or record not as expected contradicts the journey when the step that expects it
  # is proven; when it is not, the walk did not get that far.
  defp kind_after(step, acted),
    do: if(MapSet.member?(acted, step), do: :contradicted, else: :incomplete)

  @doc """
  The process tasks `ir` expects, as `[{step, task}]` in the declared order: each `task` is
  the step's `expect task:` entry, with its `"process"`, `"task"`, `"state"` and `"subject"`.
  """
  @spec expected_tasks(map()) :: [{String.t(), map()}]
  def expected_tasks(ir) do
    for step <- ir["steps"],
        %{"type" => "task"} = task <- step["body"],
        do: {step["name"], task}
  end

  defp tasks(ir, run, acted) do
    expected = expected_tasks(ir)

    if expected != [], do: ProcessTasks.sweep!(run.tenant)

    Enum.reduce(expected, {%{}, []}, fn {step, task}, {found, problems} ->
      case task_found(task, run) do
        {:ok, entry} ->
          {Map.update(found, step, [entry], &(&1 ++ [entry])), problems}

        {:error, reason} ->
          {found, problems ++ [problem(step, kind_after(step, acted), "step #{step} #{reason}")]}
      end
    end)
  end

  defp task_found(
         %{"process" => process, "task" => task, "state" => state, "subject" => subject},
         run
       ) do
    with {:ok, record} <- binding(run, subject),
         {:ok, %{state: found, instance: instance}} <-
           ProcessTasks.state(process, task, record, since: run.begun_at) do
      if Atom.to_string(found) == state,
        do:
          {:ok,
           %{process: process, task: task, state: found, subject: subject, instance: instance}},
        else:
          {:error,
           "expects task #{task} of #{process} #{state} for #{subject}, and it is #{found}"}
    else
      {:error, reason} ->
        {:error, "expects task #{task} of #{process} #{state} for #{subject}: #{reason}"}
    end
  end

  defp records(ir, run, acted) do
    for step <- ir["steps"],
        %{"type" => "expect", "record" => %{"binding" => binding, "attributes" => attributes}} <-
          step["body"],
        reason <- record_problems(binding, attributes, run) do
      problem(step["name"], kind_after(step["name"], acted), "step #{step["name"]} #{reason}")
    end
  end

  defp record_problems(binding, attributes, run) do
    case binding(run, binding) do
      {:ok, record} ->
        record = Ash.reload!(record, authorize?: false)

        for {attribute, expected} <- attributes,
            found <- [Map.get(record, String.to_existing_atom(attribute))],
            to_string(found) != to_string(expected) do
          "expects #{binding}'s #{attribute} to be #{expected}, and it is #{found}"
        end

      {:error, reason} ->
        [reason]
    end
  end
end
