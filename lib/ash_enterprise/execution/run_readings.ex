defmodule AshEnterprise.Execution.RunReadings do
  @moduledoc """
  How agent runs are doing, for the person asking (`AshAgent.Run.Reading`, ADR 0056).

      {:ok, readings} = RunReadings.read([run.id], actor: actor, tenant: tenant)
      %{reading: :stalled, reasons: [%{code: :lease_expired} | _]} = readings[run.id]

  `AshAgent.Run.Readings` gathers the recorded facts of the runs asked for and of every run in
  their trees, and `AshAgent.Run.Reading` reads them. This module gives it the resources, limits
  and tasks of this application. Nothing is written, and nothing is asked of a model.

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

  alias AshAgent.Run.{Reading, Readings}
  alias AshEnterprise.Execution.{Invocation, Run, Step}

  # Seconds, but for `attempts`.
  @limits [recent: 120, pickup: 300, recovery: 180, attempts: 3]

  # The task each wait is settled by, and the states that settle it: what the trigger that
  # applies it looks for (`AshEnterprise.Execution.Invocation`).
  @tasks %{
    awaiting_approval: {:approval_task, [:completed, :cancelled]},
    request_info: {:info_task, [:completed]},
    outcome_unknown: {:resolution_task, [:completed]},
    dispatched: {:input_task, [:completed, :cancelled]}
  }

  @doc """
  The reading of each run in `ids` that `opts[:actor]` may read in `opts[:tenant]`, by id.
  """
  @spec read([Ash.UUID.t()], keyword()) ::
          {:ok, %{optional(Ash.UUID.t()) => Reading.t()}} | {:error, term()}
  def read(ids, opts) do
    Readings.read(ids,
      run: Run,
      step: Step,
      invocation: Invocation,
      actor: Keyword.fetch!(opts, :actor),
      tenant: Keyword.fetch!(opts, :tenant),
      limits: @limits,
      tasks: @tasks,
      fields: [created: :created_on, changed: :modified_on, owner: :owner_id]
    )
  end
end
