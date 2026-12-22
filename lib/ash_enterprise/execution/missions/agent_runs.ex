defmodule AshEnterprise.Execution.Missions.AgentRuns do
  @moduledoc """
  This application's agent runs as `ash_acceptance` evidence (ADR 0089): the
  `AshAcceptance.AgentRun.Source` over `AshEnterprise.Execution.Run`, its
  `AshEnterprise.Execution.Step` rows, its `AshEnterprise.Execution.Invocation` rows and
  the audit log (`AshEnterprise.Audit.EventLog`).

  The run, its steps and its invocations go through `AshAcceptance.AgentRun.Records`,
  which reads them by field name. What the rows do not hold is added here:

    * `answer`: the run's `output` as cast (`%{"value" => value}`), read through its
      sealing;
    * `records`: what the run and those under it wrote, from the audit log: every event
      under the correlation id of the run or of one of the invocations whose resource and action are
      the target of one of the run's invocations that succeeded. The machinery's own
      writes (the run, its steps and invocations) are never targets, so they are not
      counted;
    * `tool_calls`' `target`: an invocation names a call's target, and a call with none
      (an in-loop read) keeps the name the model called it, which is what a criterion
      names it by (`AshEnterprise.Quality.Criteria`).

  ## The runs it started

  A run that gave part of its work to another agent (`AshAgent.Delegation`) is judged on the
  whole of it: the calls, the writes and the model calls of the runs under it are evidence of
  this one, so what a criterion forbids or limits is not got round by asking another agent to
  do it. Each such call stands at the step that asked for its run, under an id that names the
  run, because two runs may give a call the same id. The answer, the status and the budget
  are the run's own.

  Every read is the job runner's (`SystemActor.oban/0`), in the run's tenant: a source
  reads, it never writes, and never runs a check (`AshAcceptance.AgentRun.Source`).

  `evidence/2` takes a run already read. With `output:` it reads the run as the
  done-condition sees its final answer: completed, with that answer
  (`AshAgent.Mission.DoneCondition`).
  """

  @behaviour AshAcceptance.AgentRun.Source

  require Ash.Query

  alias AshAcceptance.AgentRun.Records
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Execution
  alias AshEnterprise.Platform.SystemActor

  @impl true
  def fetch(run_id, opts) do
    case Execution.get_agent_run(run_id, load: [:output], tenant: opts[:tenant], actor: oban()) do
      {:ok, run} -> evidence(run, opts)
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  The evidence of `run` (an `AshEnterprise.Execution.Run`, its `output` loaded unless
  `output:` is given). Options: `:tenant` (default the run's), `:output` (read the run as
  completed with this answer), `:checks`, `:changes`, `:tree`, `:refs` and `:locale`, as
  `AshAcceptance.AgentRun` names them.
  """
  @spec evidence(map(), keyword()) :: {:ok, AshAcceptance.AgentRun.t()} | {:error, term()}
  def evidence(run, opts) do
    tenant = opts[:tenant] || run.organization_id
    read = [tenant: tenant, actor: oban()]

    below = below(run, read)
    ids = [run.id | Enum.map(below, & &1.id)]

    # Run by run, the run's own first: what it asked for comes before what that led to.
    steps =
      [query: [filter: [run_id: [in: ids]], sort: [seq: :asc]]]
      |> Keyword.merge(read)
      |> Execution.list_agent_steps!()
      |> Enum.sort_by(fn step -> Enum.find_index(ids, &(&1 == step.run_id)) end)

    invocations =
      Execution.list_invocations!([query: [filter: [run_id: [in: ids]]], load: [:args]] ++ read)

    at = places(run, below, invocations)

    {status, output} =
      case Keyword.fetch(opts, :output) do
        {:ok, output} -> {:completed, output}
        :error -> {run.status, run.output}
      end

    Records.from_records(
      %{
        id: run.id,
        agent_key: run.agent_key,
        agent_version_id: run.agent_version_id,
        status: status,
        step_count: Enum.sum_by([run | below], & &1.step_count),
        error_code: run.error_code,
        blocked_on: run.blocked_on
      },
      Enum.map(steps, &step(&1, at)),
      Enum.map(invocations, &invocation(&1, at)),
      [
        answer: answer(output),
        records: records(run, invocations, tenant),
        tree: opts[:tree],
        checks: opts[:checks],
        changes: opts[:changes],
        refs: opts[:refs],
        locale: opts[:locale]
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    )
  end

  # The runs under `run`, oldest first.
  defp below(run, read) do
    Execution.list_agent_runs!(
      [query: [filter: [root_run_id: run.id], sort: [created_on: :asc, id: :asc]]] ++ read
    )
    |> Enum.reject(&(&1.id == run.id))
  end

  # The step of `run` each run under it belongs to, by run id: its call's, or that of the run
  # between them.
  defp places(run, below, invocations) do
    calls = Map.new(invocations, &{&1.id, &1})

    Enum.reduce(below, %{}, fn child, places ->
      call = calls[child.delegated_by_id]
      own = call && call.run_id == run.id && call.step_seq
      Map.put(places, child.id, own || places[child.parent_run_id] || 0)
    end)
  end

  # A step or a call of `run` as it is, and one of a run under it at that run's place.
  defp step(row, at) do
    case Map.fetch(at, row.run_id) do
      {:ok, seq} ->
        %{seq: seq, tool_calls: Enum.map(row.tool_calls || [], &under(&1, row.run_id))}

      :error ->
        row
    end
  end

  defp under(%{"id" => id} = call, run_id), do: %{call | "id" => "#{run_id}:#{id}"}
  defp under(call, _run_id), do: call

  defp invocation(row, at) do
    {id, seq} =
      case Map.fetch(at, row.run_id) do
        {:ok, seq} -> {"#{row.run_id}:#{row.tool_call_id}", seq}
        :error -> {row.tool_call_id, row.step_seq}
      end

    %{
      tool_call_id: id,
      step_seq: seq,
      target: row.target,
      args: row.args,
      approval_mode: row.approval_mode,
      status: row.status
    }
  end

  defp answer(%{"value" => value}), do: value
  defp answer(_none), do: nil

  # What the run wrote: the audited writes under its correlation ids that its own
  # succeeded invocations' targets made.
  defp records(run, invocations, tenant) do
    targets =
      for %{status: :succeeded, target: target} <- invocations, into: MapSet.new(), do: target

    correlations =
      [run.correlation_id | Enum.map(invocations, & &1.correlation_id)]
      |> Enum.flat_map(&uuid/1)
      |> Enum.uniq()

    if MapSet.size(targets) == 0 or correlations == [] do
      []
    else
      EventLog
      |> Ash.Query.filter(correlation_id in ^correlations)
      |> Ash.Query.filter(action_type in [:create, :update, :destroy])
      |> Ash.Query.sort(sequence: :asc)
      |> Ash.read!(tenant: tenant, actor: oban())
      |> Enum.map(&record/1)
      |> Enum.filter(&MapSet.member?(targets, &1["resource"] <> "." <> &1["action"]))
    end
  end

  defp record(event) do
    %{
      "resource" => name(event.resource),
      "id" => to_string(event.record_id),
      "action" => to_string(event.action)
    }
  end

  defp uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> [uuid]
      :error -> []
    end
  end

  defp uuid(_none), do: []

  defp name(resource) when is_atom(resource), do: inspect(resource)
  defp name(resource), do: to_string(resource)

  defp oban, do: SystemActor.oban()
end
