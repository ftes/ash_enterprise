defmodule AshEnterprise.Execution.RunReadings do
  @moduledoc """
  How agent runs are doing, for the person asking (`AshAgent.Run.Reading`, ADR 0056).

      {:ok, readings} = RunReadings.read([run.id], actor: actor, tenant: tenant)
      %{reading: :stalled, reasons: [%{code: :lease_expired} | _]} = readings[run.id]

  This gathers the recorded facts of the runs asked for and of every run in their trees, and
  the package's pure function reads them. Nothing is written, and nothing is asked of a model.

  ## Whose reading it is

  Runs, journals and calls are read **as `:actor`, in `:tenant`**, through their own read
  actions and policies. A run that may not be read has no entry in the answer. A person needs
  a grant to read calls, and is shown the ones made for them without it, as the assistant
  shows them (`AshEnterprise.Assistant.Requests`).

  What is under a run that may be read is compared with what is there, read without
  authorization: where the two differ, the fact is given as `:unknown`, so a run whose calls
  or children the reader may not see reads `:not_known` and never as one that has none.

  When a person decided the task a call waits on is read without authorization too, and only
  that instant leaves here: the requester of an approval may not read the task, and their run
  is no longer waiting on anyone once it is decided.

  ## What it costs

  A fixed number of queries for any number of runs, children and calls: the runs asked for,
  their trees, the last turns, the calls, and the tasks calls wait on.

  ## The limits

  Every trigger that moves a run or a call sweeps once a minute (`AshEnterprise.Execution.Run`
  and `AshEnterprise.Execution.Invocation`), and its job then waits for a place in its queue.
  `pickup` and `recovery` are several sweeps, so one that was missed is not a stall.
  """

  require Ash.Query

  alias AshAgent.Run.Reading
  alias AshEnterprise.Execution.{Invocation, Run, Step}

  # Seconds, but for `attempts`.
  @limits [recent: 120, pickup: 300, recovery: 180, attempts: 3]

  @open AshAgent.Invocation.open_statuses()

  # What the read of a run's facts needs, and nothing sealed.
  @run_fields [
    :id,
    :agent_key,
    :status,
    :blocked_on,
    :paused_at,
    :lease_expires_at,
    :claims_since_turn,
    :step_seq,
    :parent_run_id,
    :root_run_id,
    :created_on,
    :modified_on
  ]

  @call_fields [
    :id,
    :run_id,
    :owner_id,
    :target,
    :status,
    :lease_expires_at,
    :next_attempt_at,
    :deadline_at,
    :approval_expires_at,
    :resolution_requested_at,
    :attempt_count,
    :approved_by_id,
    :resolved_by_id,
    :effect_system,
    :effect_ref,
    :modified_on
  ]

  # The task each wait is settled by, and the states that settle it: what the trigger that
  # applies it looks for (`AshEnterprise.Execution.Invocation`).
  @tasks %{
    awaiting_approval: {:approval_task, [:completed, :cancelled]},
    request_info: {:info_task, [:completed]},
    outcome_unknown: {:resolution_task, [:completed]},
    dispatched: {:input_task, [:completed, :cancelled]}
  }

  # What a call is handed on to: a person (`AshEnterprise.Execution.HumanInput`), or a child run
  # (`AshAgent.Delegation`), whose id is then the call's `effect_ref`.
  @person "human_input"
  @child "ash_agent.run"

  @doc """
  The reading of each run in `ids` that `opts[:actor]` may read in `opts[:tenant]`, by id.
  """
  @spec read([Ash.UUID.t()], keyword()) ::
          {:ok, %{optional(Ash.UUID.t()) => Reading.t()}} | {:error, term()}
  def read(ids, opts) do
    opts = [actor: Keyword.fetch!(opts, :actor), tenant: Keyword.fetch!(opts, :tenant)]

    with {:ok, asked} <- rows(Run, [id: [in: ids]], [:id, :root_run_id], opts),
         {:ok, facts} <- facts(Enum.uniq(Enum.map(asked, &(&1.root_run_id || &1.id))), opts) do
      now = DateTime.utc_now()

      {:ok,
       Map.new(asked, fn %{id: id} ->
         run = run(id, facts)
         {id, Reading.read(Map.put(run, :paused_above, paused_above(id, facts)), now, @limits)}
       end)}
    end
  end

  defp facts([], _opts), do: {:ok, %{runs: %{}, tree: %{}, calls: %{}, turns: %{}}}

  defp facts(roots, opts) do
    tree = [or: [[id: [in: roots]], [root_run_id: [in: roots]]]]
    there = Keyword.put(Keyword.delete(opts, :actor), :authorize?, false)

    with {:ok, runs} <- rows(Run, tree, @run_fields, opts),
         {:ok, all} <- rows(Run, tree, [:id, :parent_run_id], there),
         of_tree = [run_id: [in: Enum.map(all, & &1.id)]],
         {:ok, turns} <- turns(of_tree, opts),
         {:ok, granted} <- rows(Invocation, of_tree, [:id], opts),
         {:ok, calls} <- rows(Invocation, of_tree, @call_fields, there),
         {:ok, calls} <- decided(calls, there) do
      {:ok,
       %{
         runs: Map.new(runs, &{&1.id, &1}),
         tree: Map.new(all, &{&1.id, &1.parent_run_id}),
         turns: Map.new(turns, &{&1.run_id, %{id: &1.id, at: &1.created_on}}),
         calls: readable(calls, MapSet.new(granted, & &1.id), opts[:actor])
       }}
    end
  end

  defp rows(resource, filter, fields, opts) do
    resource
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(^filter)
    |> Ash.Query.select(fields)
    |> Ash.read()
  end

  # The last turn of the model in each run's journal.
  defp turns(of_tree, opts) do
    Step
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(^of_tree)
    |> Ash.Query.filter(role == :assistant)
    |> Ash.Query.distinct([:run_id])
    |> Ash.Query.distinct_sort(seq: :desc)
    |> Ash.Query.select([:id, :run_id, :created_on])
    |> Ash.read()
  end

  # Each run's calls, or `:unknown` where one of them is neither granted to the reader nor
  # made for them.
  defp readable(calls, granted, actor) do
    reader = owner(actor)

    for {run_id, calls} <- Enum.group_by(calls, & &1.run_id), into: %{} do
      read? = &(&1.id in granted or (reader != nil and &1.owner_id == reader))
      {run_id, if(Enum.all?(calls, read?), do: calls, else: :unknown)}
    end
  end

  defp owner(%{id: id}) when is_binary(id), do: id
  defp owner(_machinery), do: nil

  # The calls, with the instant a person settled what each waits for. One read for each kind of
  # task.
  defp decided(calls, opts) do
    tasks = @tasks |> Map.values() |> Enum.map(&elem(&1, 0))
    {open, ended} = Enum.split_with(calls, &(&1.status in @open))

    with {:ok, open} <- Ash.load(open, tasks, opts), do: {:ok, open ++ ended}
  end

  # --- a run's facts ---------------------------------------------------------

  defp run(id, %{runs: runs} = facts) do
    case Map.fetch(runs, id) do
      {:ok, run} -> run_facts(run, facts)
      :error -> %{id: id}
    end
  end

  defp run_facts(run, facts) do
    calls = Map.get(facts.calls, run.id, [])

    run
    |> Map.take(@run_fields)
    |> Map.merge(%{
      started_at: run.created_on,
      changed_at: run.modified_on,
      last_turn: last_turn(run, facts.turns[run.id]),
      last_call: last_call(calls),
      calls_changed_at: calls_changed_at(calls),
      calls: open_calls(calls),
      children: children(run.id, facts)
    })
  end

  # A journal begins with a turn of the model, so one that has entries and no turn is one the
  # reader may not read.
  defp last_turn(%{step_seq: 0}, nil), do: nil
  defp last_turn(_run, nil), do: :unknown
  defp last_turn(_run, turn), do: turn

  # The last call that succeeded by itself: not one a person settled, and not a question a
  # person answered.
  defp last_call(:unknown), do: :unknown

  defp last_call(calls) do
    calls
    |> Enum.filter(
      &(&1.status == :succeeded and is_nil(&1.resolved_by_id) and &1.effect_system != @person)
    )
    |> case do
      [] ->
        nil

      done ->
        done |> Enum.max_by(& &1.modified_on, DateTime) |> then(&%{id: &1.id, at: &1.modified_on})
    end
  end

  defp calls_changed_at(:unknown), do: :unknown
  defp calls_changed_at([]), do: nil
  defp calls_changed_at(calls), do: calls |> Enum.map(& &1.modified_on) |> Enum.max(DateTime)

  defp open_calls(:unknown), do: :unknown

  defp open_calls(calls) do
    for call <- calls, call.status in @open do
      call
      |> Map.take(@call_fields)
      |> Map.merge(%{
        approved?: not is_nil(call.approved_by_id),
        changed_at: call.modified_on,
        decided_at: decided_at(call),
        for_person?: call.effect_system == @person,
        child_id: if(call.effect_system == @child, do: call.effect_ref)
      })
    end
  end

  defp decided_at(call) do
    with {:ok, {name, settled}} <- Map.fetch(@tasks, call.status),
         %{status: status, updated_at: at} <- Map.fetch!(call, name),
         true <- status in settled do
      at
    else
      _nobody_yet -> nil
    end
  end

  # The runs `id` started: each as its own facts, and a run that may not be read as what is
  # known of it, which is that it is there.
  defp children(id, %{tree: tree} = facts) do
    for {child, ^id} <- tree, do: run(child, facts)
  end

  # The run above `id` that is paused, and holds it.
  defp paused_above(id, %{tree: tree, runs: runs} = facts) do
    case tree[id] do
      nil ->
        nil

      above ->
        case runs do
          %{^above => %{paused_at: nil}} -> paused_above(above, facts)
          %{^above => _paused} -> above
          _may_not_be_read -> :unknown
        end
    end
  end
end
