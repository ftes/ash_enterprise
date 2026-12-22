defmodule AshEnterprise.Forecast.Cases do
  @moduledoc """
  What a forecast counts: cases, not instances (ADR 0098; plan §5 F1).

  The issued run, its review, the induction corpus and the history backtest all
  read this module, so they cannot disagree about which work counts or how it ended.

  ## Which instances

  Only `:live` ones. A `:scenario`, `:eval` or `:shadow` run is not evidence of
  what happens to real work, and an instance with no execution context is not
  live (`AshBpmn.ExecutionContext`). The context is set when an instance is
  created and no action changes it, so reading it today says what it was then.

  ## A superseded instance is not an ending

  Its work goes on in the instance that replaced it, so the two are one case:
  it starts when the first of them started and stands where the last of them
  stands. Both ways `ash_bpmn` supersedes are followed, a restart onto another
  definition and a recurring process's newer run. A replacement that cannot be
  read leaves the case `:unknown` from that moment, never ended and never open.

  ## How a case stands

  | Standing | What the engine recorded |
  |---|---|
  | `:completed` | it reached an end event; the only success |
  | `:errored` | it reached an error end event: a designed "no" |
  | `:failed` | the engine gave up; the work is still owed |
  | `:cancelled` | somebody stopped it |
  | `:still_open` | none of these yet |
  | `:unknown` | its replacement cannot be read |

  `:failed` can be retried, and `ash_bpmn` records no event for the retry itself:
  a retried case reads as `:failed` until it ends some other way.

  ## One question, asked at an age

  A forecast asks whether a case open at an instant will have completed within the
  horizon after *that instant* (`outcome/4`), never after the case started. The
  history that answers it is `comparable/4`: the cases that were themselves still
  open at the same age. A case that has been stuck for weeks is compared with
  others that lasted weeks, not with every case that ever started.

  A case enters that history only when its whole window has closed, however early
  it ended. Counting the quick endings as soon as they happen, and the slow ones a
  week later, would fill the recent history with quick endings.

  ## How far a case has got

  `last_step/2` is the step the case had most recently finished: a task a person
  decided, an automatic step, a child process, or a message, signal or condition it
  was waiting for. A timer is not one, because a reminder leaves the same event as a
  wait that ran out. With parallel branches it is whichever step finished last.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.{Instance, ProcessEvent}

  @endings %{
    instance_completed: :completed,
    instance_errored: :errored,
    instance_failed: :failed,
    instance_cancelled: :cancelled
  }

  @standings [:instance_superseded | Map.keys(@endings)]

  # `ash_bpmn` names the end of a step by what the step was.
  @finished_steps [
    :node_completed,
    :task_completed,
    :child_completed,
    :message_received,
    :signal_received,
    :condition_met
  ]

  @kinds [:instance_started | @standings ++ @finished_steps]

  @typedoc "What was recorded about one subject type: its live instances and their events."
  @type log :: %{instances: [Instance.t()], events: [ProcessEvent.t()]}

  @type standing :: :completed | :errored | :failed | :cancelled | :still_open | :unknown

  @typedoc """
  One case as it was known at an instant. `id` is the instance carrying it then,
  `first` the instance it started as, `changes` each change of standing and
  `steps` each step finished, both oldest first.
  """
  @type t :: %{
          id: Ecto.UUID.t(),
          instance_ids: [Ecto.UUID.t()],
          first: Instance.t(),
          started_at: DateTime.t(),
          changes: [{DateTime.t(), standing()}],
          steps: [{DateTime.t(), step()}]
        }

  @typedoc "A step of a process: the definition that declares it, and its node there."
  @type step :: {definition_id :: Ecto.UUID.t(), node_id :: String.t()}

  @doc "The live cases of a subject type, from events recorded at or before `until`."
  @spec known_at(String.t(), term(), DateTime.t()) :: [t()]
  def known_at(subject_type, tenant, %DateTime{} = until) do
    subject_type |> load(tenant, until) |> at(until)
  end

  @doc """
  Reads a subject type's log once, for a caller that asks about many instants.
  With `until`, later events are not read at all.
  """
  @spec load(String.t(), term(), DateTime.t() | nil) :: log()
  def load(subject_type, tenant, until \\ nil) do
    Instance
    |> Ash.Query.filter(
      subject_type in ^subject_types(subject_type) and execution_context == :live
    )
    |> read_instances(tenant)
    |> with_events(tenant, until)
  end

  @doc """
  The stored forms of a subject type name.

  `ash_bpmn` writes the subject's module through `to_string/1`, so a real
  instance carries `"Elixir.MyApp.Thing"` while a spec usually names
  `"MyApp.Thing"`. Both name the same subject, so the log is read by both: the
  alternative is a forecast that silently sees nothing.
  """
  @spec subject_types(String.t()) :: [String.t()]
  def subject_types("Elixir." <> bare = subject_type), do: [subject_type, bare]
  def subject_types(subject_type), do: [subject_type, "Elixir." <> subject_type]

  @doc """
  The cases these instances belong to, followed forward through whatever
  superseded them, from events recorded at or before `until`.
  """
  @spec following([Ecto.UUID.t()], term(), DateTime.t()) :: [t()]
  def following(ids, tenant, %DateTime{} = until) do
    ids |> follow(tenant, %{}) |> Map.values() |> with_events(tenant, until) |> at(until)
  end

  @doc "How a case stood at `instant`."
  @spec standing(t(), DateTime.t()) :: standing()
  def standing(%{changes: changes}, %DateTime{} = instant) do
    changes
    |> Enum.take_while(fn {at, _standing} -> not after?(at, instant) end)
    |> List.last({nil, :still_open})
    |> elem(1)
  end

  @doc "The step a case had finished last at `instant`, or `nil` when none was recorded."
  @spec last_step(t(), DateTime.t()) :: step() | nil
  def last_step(%{steps: steps}, %DateTime{} = instant) do
    steps
    |> Enum.take_while(fn {at, _step} -> not after?(at, instant) end)
    |> List.last({nil, nil})
    |> elem(1)
  end

  @doc "The instant the window that opens at `from` closes."
  @spec window_end(DateTime.t(), pos_integer()) :: DateTime.t()
  def window_end(%DateTime{} = from, horizon_days), do: DateTime.add(from, horizon_days, :day)

  @doc """
  How a case open at `from` stood when the horizon after it had passed, as known
  at `known_at`.

  `:pending` while that window is open, whatever has happened inside it so far, and
  `:not_open` when the case had already ended at `from`, so the question was not
  about it. `:unknown` is returned as such: it is no outcome, and no failure.
  """
  @spec outcome(t(), DateTime.t(), pos_integer(), DateTime.t()) ::
          standing() | :pending | :not_open
  def outcome(case_item, %DateTime{} = from, horizon_days, %DateTime{} = known_at) do
    window_end = window_end(from, horizon_days)

    cond do
      after?(window_end, known_at) -> :pending
      standing(case_item, from) != :still_open -> :not_open
      true -> standing(case_item, window_end)
    end
  end

  @doc "How long a case had been going at `instant`, in microseconds."
  @spec age(t(), DateTime.t()) :: integer()
  def age(%{started_at: started_at}, %DateTime{} = instant),
    do: DateTime.diff(instant, started_at, :microsecond)

  @doc """
  The cases that were still open at `age`, each with how it stood one horizon
  later, from what was known at `cutoff`.

  An age of `0` asks about a case that has just started. A case open at the cutoff
  is never in its own history: its window is still to come.
  """
  @spec comparable([t()], non_neg_integer(), pos_integer(), DateTime.t()) :: [{t(), standing()}]
  def comparable(cases, age, horizon_days, %DateTime{} = cutoff) do
    for case_item <- cases,
        from = DateTime.add(case_item.started_at, age, :microsecond),
        outcome = outcome(case_item, from, horizon_days, cutoff),
        outcome not in [:pending, :not_open],
        do: {case_item, outcome}
  end

  # --- building cases -------------------------------------------------------

  @doc "The cases in a loaded log, from events recorded at or before `until`."
  @spec at(log(), DateTime.t()) :: [t()]
  def at(%{instances: instances, events: events}, %DateTime{} = until) do
    events =
      events
      |> Enum.filter(&(&1.kind in @kinds and not after?(&1.recorded_at, until)))
      |> Enum.group_by(& &1.instance_id)

    # An instance whose start was not recorded by then was not known then.
    started =
      for instance <- instances,
          evs = Map.get(events, instance.id, []),
          start = Enum.find(evs, &(&1.kind == :instance_started)),
          into: %{},
          do: {instance.id, %{instance: instance, started_at: start.recorded_at, events: evs}}

    started
    |> Map.keys()
    |> Enum.group_by(&carrier(&1, started))
    |> Enum.map(fn {id, members} -> to_case(id, Enum.map(members, &started[&1]), started) end)
    |> Enum.sort_by(& &1.id)
  end

  defp to_case(id, members, started) do
    first = Enum.min_by(members, & &1.started_at, DateTime)

    changes =
      for member <- members,
          event <- member.events,
          event.kind in @standings,
          do: change(event, member.instance, started)

    steps =
      for member <- members,
          event <- member.events,
          event.kind in @finished_steps,
          event.node_id != nil,
          do: {event.recorded_at, {member.instance.definition_id, event.node_id}}

    %{
      id: id,
      instance_ids: members |> Enum.map(& &1.instance.id) |> Enum.sort(),
      first: first.instance,
      started_at: first.started_at,
      changes: Enum.sort_by(changes, &elem(&1, 0), DateTime),
      steps: Enum.sort_by(steps, &elem(&1, 0), DateTime)
    }
  end

  # The case stands open again from its replacement's start, which the engine
  # records just before the superseding itself.
  defp change(%{kind: :instance_superseded} = event, instance, started) do
    case Map.fetch(started, instance.superseded_by_instance_id) do
      {:ok, next} -> {next.started_at, :still_open}
      :error -> {event.recorded_at, :unknown}
    end
  end

  defp change(event, _instance, _started),
    do: {event.recorded_at, Map.fetch!(@endings, event.kind)}

  # The link is today's column, but it is set once and names an instance that
  # started as this one ended. Before that start the replacement is not in
  # `started`, so a later supersede is not known here.
  defp carrier(id, started) do
    next = started[id].instance.superseded_by_instance_id
    if is_map_key(started, next), do: carrier(next, started), else: id
  end

  # --- reads ----------------------------------------------------------------

  defp follow([], _tenant, found), do: found

  defp follow(ids, tenant, found) do
    read = Instance |> Ash.Query.filter(id in ^ids) |> read_instances(tenant)
    found = Enum.into(read, found, &{&1.id, &1})

    read
    |> Enum.map(& &1.superseded_by_instance_id)
    |> Enum.reject(&(is_nil(&1) or is_map_key(found, &1)))
    |> Enum.uniq()
    |> follow(tenant, found)
  end

  defp read_instances(query, tenant) do
    query
    |> Ash.Query.select([
      :id,
      :superseded_by_instance_id,
      :trigger_depth,
      :parent_instance_id,
      :definition_id
    ])
    |> Ash.read!(tenant: tenant, authorize?: false)
  end

  defp with_events([], _tenant, _until), do: %{instances: [], events: []}

  defp with_events(instances, tenant, until) do
    ids = Enum.map(instances, & &1.id)

    events =
      ProcessEvent
      |> Ash.Query.filter(instance_id in ^ids)
      |> recorded_by(until)
      |> Ash.Query.select([:instance_id, :kind, :node_id, :recorded_at])
      |> Ash.Query.sort(recorded_at: :asc, id: :asc)
      |> Ash.read!(tenant: tenant, authorize?: false)

    %{instances: instances, events: events}
  end

  defp recorded_by(query, nil), do: query
  defp recorded_by(query, until), do: Ash.Query.filter(query, recorded_at <= ^until)

  defp after?(left, right), do: DateTime.compare(left, right) == :gt
end
