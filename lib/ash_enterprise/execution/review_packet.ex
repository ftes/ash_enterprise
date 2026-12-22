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
  alias AshAgent.ReviewPacket, as: Core
  alias AshAgent.ReviewPacket.Escalation
  alias AshEnterprise.Bpmn.{HumanTask, ProcessEvent}
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{EditSet, InfoRequest, Invocation}

  @invocation to_string(Invocation)
  @approval_key AshEnterprise.Execution.Approval.key()

  @doc "The fields a task needs loaded for `build/2`."
  @spec task_fields() :: [atom()]
  def task_fields,
    do: [:id, :subject_type, :subject_id, :node_id, :instance_id, :due_at, :organization_id]

  @doc "The packet's sections, in the order a reviewer reads them."
  @spec sections() :: [atom()]
  defdelegate sections, to: AshAgent.ReviewPacket

  @doc """
  The packet for `task`, read with `opts` (`actor`, `tenant`): the `sections` asked for
  (all of them by default), each under its name, and the invocation as `:invocation`.
  `nil` for a task that is not an invocation's approval task.
  """
  @spec build(struct(), keyword(), [atom()]) :: map() | nil
  def build(task, opts, sections \\ AshAgent.ReviewPacket.sections())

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
  defp unreadable(:escalation, task), do: escalation(task)
  defp unreadable(section, task), do: Core.unreadable(section, task)

  defp read_invocation(id, opts) do
    case Execution.get_invocation(id, Keyword.put(opts, :load, [:recorded?])) do
      {:ok, invocation} -> {:ok, invocation}
      {:error, _not_found_or_forbidden} -> :unreadable
    end
  end

  # --- target and arguments -------------------------------------------------------

  defp target(invocation, resolved), do: Core.target(invocation, resolved)

  defp arguments(%{recorded?: false}, _target, _opts), do: :erased

  defp arguments(invocation, {:ok, %{resource: resource, action: action}}, opts) do
    invocation |> Executor.stored_args(opts) |> Core.arguments(resource, action)
  rescue
    _cannot_open -> :unreadable
  end

  defp arguments(_invocation, {:error, _unresolvable}, _opts), do: :unreadable

  @doc """
  The inputs of the target named `target` that it marks sensitive (an argument, or an
  accepted attribute), as strings: they are named, never shown. `:all` when the target
  no longer resolves, so nothing about it can be shown as safe.
  """
  @spec sensitive_inputs(String.t()) :: [String.t()] | :all
  defdelegate sensitive_inputs(target), to: Core

  # --- currency -------------------------------------------------------------------

  @doc """
  Whether the approval `invocation` waits for would still bind it now: `{:current, nil}`,
  `{:stale, reason}`, `{:decided, status}` for a row that has moved on, or
  `{:unknown, why}`.
  """
  @spec currency(map() | nil) :: {:current | :stale | :decided | :unknown, term()}
  def currency(invocation), do: Core.currency(invocation, &stale_reason/1)

  defp stale_reason(invocation) do
    Approval.stale_reason(invocation, tenant: invocation.organization_id) ||
      EditSet.stale_reason(invocation, invocation.organization_id)
  end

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
  def evidence(invocation, trace),
    do: Core.evidence(invocation, trace, AshEnterprise.ExecutionSources.names())

  @doc """
  The decisions evaluated for `invocation`'s request, from its `trace`: `{:ok,
  decisions}` when the decision records were read whole (an empty list then means none
  was evaluated), `{:incomplete, decisions, why}` when they were not, so the reviewer is
  never told no decision exists when it could not be read.
  """
  @spec decisions({:ok, [map()], [map()]} | {:unknown, atom()}) ::
          {:ok, [map()]} | {:incomplete, [map()], term()}
  def decisions(trace), do: Core.decisions(trace, AshEnterprise.ExecutionSources.names())

  # --- due and escalation ----------------------------------------------------------

  defp due(task, invocation), do: Core.due(task, invocation)

  defp escalation(task) do
    ProcessEvent
    |> Ash.Query.filter(task_id == ^task.id and kind in ^Escalation.kinds())
    |> Ash.Query.sort(inserted_at: :asc)
    |> Ash.read(authorize?: false, tenant: task.organization_id)
    |> case do
      {:ok, events} -> Escalation.events(events)
      {:error, _error} -> :unreadable
    end
  end

  # --- questions ---------------------------------------------------------------------

  defp questions(invocation) do
    keys = [@approval_key, InfoRequest.key()]

    HumanTask
    |> Ash.Query.filter(
      subject_type == @invocation and subject_id == ^invocation.id and node_id in ^keys
    )
    |> Ash.Query.sort(inserted_at: :asc)
    |> Ash.read!(authorize?: false, tenant: invocation.organization_id)
    |> Escalation.questions(@approval_key)
  end
end
