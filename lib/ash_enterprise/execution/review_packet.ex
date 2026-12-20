defmodule AshEnterprise.Execution.ReviewPacket do
  @moduledoc """
  What a reviewer is shown about an invocation's approval task (R2 HW-02..06, N4): the
  sections the approvals surface lays out beside the task
  (`AshEnterprise.Bpmn.Calculations.ReviewPacket`).

    * **Target**: the action that would run and what its effects declaration says it
      does.
    * **Reason**: why the request was made, in the requester's own words (the
      invocation's `reason`, `AshAgent.Invocation`), or nil when none was given. It is
      the requester's text, an agent's as often as a person's: the reviewer reads it as
      a claim to check, it is rendered as escaped text, and it binds nothing.
    * **Arguments**: the request's arguments, named and typed by the target's input
      schema (the one a model is shown, `AshAi.Tool.Schema.for_action/3`), with the
      subject's key for an update or a destroy.
    * **Edits**: what the run wrote (`AshEnterprise.Execution.EditSet`): the record edits from
      the audit log by the run's correlation id, each record as the viewer reads it, the file
      edits, the footprint with any undeclared write flagged, and the coverage. A set that could
      not be read whole is `incomplete`, never empty, and an incomplete set has no digest.
    * **Digest**: the `approval_digest` an approval binds (RFC 9396 details, RFC 8785
      canonical JSON).
    * **Currency**: whether the approval would still bind the request now,
      `AshAgent.Invocation.Approval.stale_reason/2`: `{:current, nil}`,
      `{:stale, reason}`, `{:decided, status}` once the row has moved on, or
      `{:unknown, why}`. Anything this module cannot establish is unknown, never current:
      a request the reader cannot read, nothing bound, a check that raised.
    * **Evidence** and **decisions**: what the request's trace holds, read as the
      viewer (`AshEnterprise.Execution.Entry`): the decision entries with their matched
      rules, and references to the observations, the subject's version and the work
      the request belongs to. Contents stay sealed in their records. A trace that could
      not be read whole (a source that failed, timed out, did not answer or has more),
      or a request with no correlation id to find its decisions by, makes the section
      incomplete, never empty: "no decision was evaluated" is said only when the
      decision records were read and hold none.
    * **Due** and **escalation**: the task's `due_at`, the approval window's end, and
      what the engine recorded about escalating the task.
    * **Questions**: an approver's request for more information and the requester's
      answer (`AshEnterprise.Execution.InfoRequest`), oldest first.

  The invocation is read as the viewer, so a reader who may not read it learns nothing
  about it. The questions and the escalation events are read with the engine's
  authority, for this task's invocation only, once the viewer has been shown the task
  itself: they are part of what is under review.
  """

  require Ash.Query

  alias AshAgent.Invocation.{Approval, Executor, Target}
  alias AshEnterprise.Bpmn.{HumanTask, ProcessEvent}
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{EditSet, InfoRequest, Invocation}

  @invocation to_string(Invocation)
  @approval_key AshEnterprise.Execution.Approval.key()

  @doc "The fields a task needs loaded for `build/2`."
  @spec task_fields() :: [atom()]
  def task_fields,
    do: [:id, :subject_type, :subject_id, :node_id, :instance_id, :due_at, :organization_id]

  @sections [
    :target,
    :reason,
    :arguments,
    :edits,
    :digest,
    :currency,
    :evidence,
    :decisions,
    :due,
    :escalation,
    :questions
  ]

  @doc "The packet's sections, in the order a reviewer reads them."
  @spec sections() :: [atom()]
  def sections, do: @sections

  @doc """
  The packet for `task`, read with `opts` (`actor`, `tenant`): the `sections` asked for
  (all of them by default), each under its name, and the invocation as `:invocation`.
  `nil` for a task that is not an invocation's approval task.
  """
  @spec build(struct(), keyword(), [atom()]) :: map() | nil
  def build(task, opts, sections \\ @sections)

  def build(
        %{subject_type: @invocation, node_id: @approval_key, instance_id: nil} = task,
        opts,
        sections
      ) do
    case read_invocation(task.subject_id, opts) do
      {:ok, invocation} ->
        context = %{task: task, invocation: invocation, opts: opts}

        sections
        |> Map.new(&{&1, section(&1, context)})
        |> Map.put(:invocation, invocation)

      :unreadable ->
        sections
        |> Map.new(&{&1, unreadable(&1, task)})
        |> Map.put(:invocation, nil)
    end
  end

  def build(_task, _opts, _sections), do: nil

  defp section(:target, %{invocation: invocation}),
    do: target(invocation, Target.resolve(invocation.target))

  defp section(:arguments, %{invocation: invocation, opts: opts}),
    do: arguments(invocation, Target.resolve(invocation.target), opts)

  defp section(:edits, %{invocation: invocation, opts: opts}),
    do: EditSet.read(invocation, Target.resolve(invocation.target), opts)

  defp section(:reason, %{invocation: invocation}), do: invocation.reason
  defp section(:digest, %{invocation: invocation}), do: invocation.approval_digest
  defp section(:currency, %{invocation: invocation}), do: currency(invocation)

  defp section(:evidence, %{invocation: invocation, opts: opts}),
    do: evidence(invocation, trace(invocation, opts))

  defp section(:decisions, %{invocation: invocation, opts: opts}),
    do: decisions(trace(invocation, opts))

  defp section(:due, %{task: task, invocation: invocation}), do: due(task, invocation)
  defp section(:escalation, %{task: task}), do: escalation(task)
  defp section(:questions, %{invocation: invocation}), do: questions(invocation)

  # A reader who may see the task but not the request it is about learns nothing about
  # the request: what cannot be read is said to be unreadable, never empty or current.
  defp unreadable(:currency, _task), do: {:unknown, :unreadable}
  defp unreadable(:due, task), do: %{due_at: task.due_at, expires_at: nil}
  defp unreadable(:escalation, task), do: escalation(task)
  defp unreadable(_section, _task), do: :unreadable

  defp read_invocation(id, opts) do
    case Execution.get_invocation(id, Keyword.put(opts, :load, [:recorded?])) do
      {:ok, invocation} -> {:ok, invocation}
      {:error, _not_found_or_forbidden} -> :unreadable
    end
  end

  # --- target and arguments -------------------------------------------------------

  defp target(invocation, {:ok, %{resource: resource, action: action}}),
    do: %{
      name: invocation.target,
      resource: resource,
      action: action.name,
      effect: invocation.effects
    }

  defp target(invocation, {:error, _unresolvable}),
    do: %{name: invocation.target, resource: nil, action: nil, effect: invocation.effects}

  defp arguments(%{recorded?: false}, _target, _opts), do: :erased

  defp arguments(invocation, {:ok, %{resource: resource, action: action}}, opts) do
    args = invocation |> Executor.stored_args(opts) |> stringify()
    {keys_schema, properties} = schema(AshAi.Tool.Schema.for_action(nil, resource, action))
    sensitive = sensitive_inputs(resource, action)

    declared =
      for {name, property} <- properties do
        %{
          name: name,
          type: property_value(property, :type),
          description: property_value(property, :description),
          value: if(name in sensitive, do: :sensitive, else: Map.get(args, name))
        }
      end

    # The subject's key, which is not an input: an update or a destroy names its record.
    keys =
      for {name, value} <- args, not Map.has_key?(properties, name) do
        %{
          name: name,
          type: property_value(Map.get(keys_schema, name), :type),
          description: nil,
          value: value
        }
      end

    {:ok, Enum.sort_by(keys, & &1.name) ++ Enum.sort_by(declared, & &1.name)}
  rescue
    _cannot_open -> :unreadable
  end

  defp arguments(_invocation, {:error, _unresolvable}, _opts), do: :unreadable

  # A tool's schema names the subject's key at the top and the action's inputs under
  # `input`.
  defp schema(schema) do
    {input, keys} = schema |> property_value(:properties) |> stringify() |> Map.pop("input")
    {keys, input |> property_value(:properties) |> stringify()}
  end

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp stringify(_none), do: %{}

  @doc """
  The inputs of the target named `target` that it marks sensitive (an argument, or an
  accepted attribute), as strings: they are named, never shown. `:all` when the target
  no longer resolves, so nothing about it can be shown as safe.
  """
  @spec sensitive_inputs(String.t()) :: [String.t()] | :all
  def sensitive_inputs(target) do
    case Target.resolve(target) do
      {:ok, %{resource: resource, action: action}} -> sensitive_inputs(resource, action)
      {:error, _unresolvable} -> :all
    end
  end

  defp sensitive_inputs(resource, action) do
    # A generic action accepts no attributes: only its arguments can be sensitive.
    accepted =
      (Map.get(action, :accept) || [])
      |> Enum.map(&Ash.Resource.Info.attribute(resource, &1))
      |> Enum.reject(&is_nil/1)

    for %{sensitive?: true, name: name} <- action.arguments ++ accepted, do: to_string(name)
  end

  defp property_value(property, key) when is_map(property),
    do: Map.get(property, key) || Map.get(property, to_string(key))

  defp property_value(_property, _key), do: nil

  # --- currency -------------------------------------------------------------------

  @pending [:awaiting_approval, :request_info]

  @doc """
  Whether the approval `invocation` waits for would still bind it now: `{:current, nil}`,
  `{:stale, reason}`, `{:decided, status}` for a row that has moved on, or
  `{:unknown, why}`.
  """
  @spec currency(map() | nil) :: {:current | :stale | :decided | :unknown, term()}
  def currency(%{status: :stale} = invocation), do: {:stale, invocation.error_code || :unknown}

  def currency(%{status: status, approval_digest: digest} = invocation) when status in @pending do
    if is_binary(digest) and digest != "" do
      case Approval.stale_reason(invocation, tenant: invocation.organization_id) ||
             EditSet.stale_reason(invocation, invocation.organization_id) do
        nil -> {:current, nil}
        reason -> {:stale, reason}
      end
    else
      {:unknown, :unbound}
    end
  rescue
    _check_failed -> {:unknown, :unchecked}
  end

  def currency(%{status: status}) when is_atom(status) and not is_nil(status),
    do: {:decided, status}

  def currency(_unknown), do: {:unknown, :unreadable}

  # --- evidence and decisions, from the trace as the viewer ------------------------

  # The decisions behind a request are found by its correlation id: a request with none
  # cannot say whether a decision was evaluated, so it is unknown, never "none".
  defp trace(%{correlation_id: id}, opts) when is_binary(id) and id != "" do
    case Execution.trace(%{correlation_id: id}, opts) do
      {:ok, %{entries: entries, sources: reports}} -> {:ok, entries, reports}
      {:error, _error} -> {:unknown, :unread}
    end
  end

  defp trace(_invocation, _opts), do: {:unknown, :no_correlation}

  @observations [:judgment, :case_result]

  @doc """
  The evidence references behind `invocation` from its `trace` (`{:ok, entries,
  reports}`, or `{:unknown, why}`): `{:ok, refs}` when every source was read whole, or
  `{:incomplete, refs, why}` when the trace could not establish all of it. A source that
  could not be read leaves a gap, never an absence: its gap entry is not evidence. The
  work the request belongs to is cited only where the trace, read as the viewer, holds
  it.
  """
  @spec evidence(map(), {:ok, [map()], [map()]} | {:unknown, atom()}) ::
          {:ok, [String.t()]} | {:incomplete, [String.t()], term()}
  def evidence(invocation, trace) do
    subject =
      for %{"resource" => resource, "id" => id} = precondition <- invocation.preconditions || [],
          do: subject_ref(short(resource), id, precondition)

    case trace do
      {:ok, entries, reports} ->
        observed =
          for %{kind: :observation, source: source, source_ref: ref} <- entries,
              source in @observations,
              do: ref

        read_whole(subject ++ held_parents(invocation, entries) ++ observed, reports)

      {:unknown, why} ->
        {:incomplete, subject, why}
    end
  end

  # A call to start another agent is bound to that agent's version
  # (`AshAgent.Delegation.Binding`): the approver is shown which one.
  defp subject_ref(_resource, _id, %{"agent" => agent, "version" => version}),
    do: "agent:#{agent}@#{version}"

  defp subject_ref(resource, id, precondition),
    do: "#{resource}:#{id}@#{precondition["version_number"]}"

  # Every source bears on evidence: any one not read whole leaves it incomplete.
  defp read_whole(refs, reports) do
    case unread(reports, fn _source -> true end) do
      [] -> {:ok, refs}
      unread -> {:incomplete, refs, {:unread, unread}}
    end
  end

  # The work the request belongs to, cited only where the viewer's trace holds it.
  defp held_parents(invocation, entries) do
    read = MapSet.new(entries, & &1.source_ref)

    [
      invocation.run_id && "run:#{invocation.run_id}",
      invocation.process_instance_id && "process_instance:#{invocation.process_instance_id}",
      invocation.parent_invocation_id && "invocation:#{invocation.parent_invocation_id}"
    ]
    |> Enum.filter(&(is_binary(&1) and MapSet.member?(read, &1)))
  end

  @doc """
  The decisions evaluated for `invocation`'s request, from its `trace`: `{:ok,
  decisions}` when the decision records were read whole (an empty list then means none
  was evaluated), `{:incomplete, decisions, why}` when they were not, so the reviewer is
  never told no decision exists when it could not be read.
  """
  @spec decisions({:ok, [map()], [map()]} | {:unknown, atom()}) ::
          {:ok, [map()]} | {:incomplete, [map()], term()}
  def decisions({:ok, entries, reports}) do
    decisions =
      for %{kind: :decision, source: :evaluation} = entry <- entries do
        %{definition_ref: entry.definition_ref, summary: entry.summary, status: entry.status}
      end

    case unread(reports, &(&1 == :evaluation)) do
      [] -> {:ok, decisions}
      unread -> {:incomplete, decisions, {:unread, unread}}
    end
  end

  def decisions({:unknown, why}), do: {:incomplete, [], why}

  # The sources a trace did not read whole (`:more` included: the rest is unread too),
  # among those `relevant?` says matter, plus any source missing from the reports.
  defp unread(reports, relevant?) do
    reported = MapSet.new(reports, & &1.source)

    missing =
      for name <- AshEnterprise.ExecutionSources.names(),
          relevant?.(name),
          not MapSet.member?(reported, name),
          do: name

    failed =
      for %{source: source, status: status} <- reports,
          relevant?.(source),
          status != :complete,
          do: source

    failed ++ missing
  end

  # --- due and escalation ----------------------------------------------------------

  defp due(task, invocation),
    do: %{due_at: task.due_at, expires_at: invocation.approval_expires_at}

  @escalation_kinds [
    :timer_fired,
    :task_escalated,
    :task_claimed,
    :task_completed,
    :escalation_reached_nobody,
    :escalation_failed,
    :notice_undelivered,
    :notice_failed
  ]

  defp escalation(task) do
    ProcessEvent
    |> Ash.Query.filter(task_id == ^task.id and kind in ^@escalation_kinds)
    |> Ash.Query.sort(inserted_at: :asc)
    |> Ash.read(authorize?: false, tenant: task.organization_id)
    |> case do
      {:ok, events} -> escalation_events(events)
      {:error, _error} -> :unreadable
    end
  end

  # What the engine recorded about escalating the task (`ash_bpmn` DESIGN.md §11.6, §11.7),
  # one entry per fact: whom it added, that it reached nobody or failed, and whether the
  # people were told. An escalation answered by the resolver writes a `:task_escalated` and
  # a `:timer_fired` with one key; the first says whom it added, so the second is not shown
  # again. A `:timer_fired` with no such partner was written before escalations added
  # people, and reads as it always did.
  defp escalation_events(events) do
    escalated_keys =
      for %{kind: :task_escalated, data: %{"key" => key}} <- events, into: MapSet.new(), do: key

    for event <- events,
        kind = escalation_kind(event.kind, event.data || %{}, escalated_keys),
        kind != nil,
        do: %{at: event.inserted_at, kind: kind}
  end

  # Escalation only adds people (DESIGN.md §11.6). On a claimed task the people added cannot
  # act until the holder delegates to one of them, so the line says it was held.
  defp escalation_kind(:task_escalated, %{"held_by" => %{}} = data, _keys),
    do: {:escalated_while_held, length(data["added"] || [])}

  defp escalation_kind(:task_escalated, data, _keys),
    do: {:escalated, length(data["added"] || [])}

  # A claim or decision by someone who could act only because an escalation added them.
  defp escalation_kind(:task_claimed, %{"authority" => "escalation"}, _keys),
    do: :claimed_on_escalation

  defp escalation_kind(:task_completed, %{"authority" => "escalation"}, _keys),
    do: :decided_on_escalation

  defp escalation_kind(kind, _data, _keys) when kind in [:task_claimed, :task_completed],
    do: nil

  defp escalation_kind(:escalation_reached_nobody, _data, _keys), do: :reached_nobody

  defp escalation_kind(:escalation_failed, %{"timer_kind" => "escalate"}, _keys), do: :failed

  defp escalation_kind(:notice_undelivered, %{"notice" => "escalated"}, _keys),
    do: :not_delivered

  defp escalation_kind(:notice_failed, %{"notice" => "escalated"}, _keys), do: :notice_failed

  defp escalation_kind(:timer_fired, %{"timer_kind" => "escalate"} = data, keys) do
    case data do
      %{"handler" => "signal"} ->
        :signalled

      # Before escalations added people, a host without a handler fired with "none".
      %{"handler" => "none"} ->
        :reached_nobody

      %{"key" => key} when is_binary(key) ->
        if MapSet.member?(keys, key), do: nil, else: :escalated

      _legacy ->
        :escalated
    end
  end

  defp escalation_kind(_kind, _data, _keys), do: nil

  # --- questions ---------------------------------------------------------------------

  defp questions(invocation) do
    keys = [@approval_key, InfoRequest.key()]

    HumanTask
    |> Ash.Query.filter(
      subject_type == @invocation and subject_id == ^invocation.id and node_id in ^keys
    )
    |> Ash.Query.sort(inserted_at: :asc)
    |> Ash.read!(authorize?: false, tenant: invocation.organization_id)
    |> pair()
  end

  # Each request for more information, with the answer the requester gave to the task
  # opened for it (the next information task).
  defp pair(tasks) do
    {asked, answers} = Enum.split_with(tasks, &(&1.node_id == @approval_key))
    asked = Enum.filter(asked, &(&1.status == :completed and &1.outcome == "request_info"))

    asked
    |> Enum.with_index()
    |> Enum.map(fn {task, index} ->
      answer = Enum.at(answers, index)

      %{
        question: task.comment,
        asked_at: task.updated_at,
        asked_by_id: task.decided_by_id,
        answer: answer && answer.status == :completed && answer.comment,
        answered_at: answer && answer.status == :completed && answer.updated_at,
        due_at: answer && answer.due_at
      }
    end)
  end

  defp short(resource) when is_binary(resource),
    do: resource |> String.split(".") |> List.last()

  defp short(resource), do: inspect(resource)
end
