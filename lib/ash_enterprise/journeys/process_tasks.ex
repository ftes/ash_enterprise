defmodule AshEnterprise.Journeys.ProcessTasks do
  @moduledoc """
  Where a process task stands, for a journey's `expect task:`: read, never made.

  The browser tier asks it of the seeded world (`AshEnterpriseWeb.E2E.JourneyHost`), and a
  deployment asks it of an operated run (`AshEnterprise.Journeys.OperatedProof`).

  The process the journey names must be one the process registry knows
  (`AshEnterprise.Journeys.Processes`), and its instance is the one about the subject
  record, in that record's organization, under a definition with that key. An instance is
  about a record when the record is its subject, or when its subject is an occurrence whose
  subject is the record: a recipe starts its process with the occurrence that matched as
  the subject. With `since:`, only an instance started at or after that instant counts, so
  an earlier run's instance about the same record is not this run's.

  The task waits while it is open or claimed, and is completed once done. No instance, two
  instances, a task not reached or cancelled, or an instance that failed before it, is an
  error naming what was found.

  ## Waiting for a process that is still moving

  A deployment runs its processes through Oban: the trigger sweep starts an instance, and
  the job that advances it to its task runs only once the start has committed, a few seconds
  later. `await/4` asks `state/4` again until the answer is one the process can no longer
  change, or a deadline passes. Only two answers are still moving: no instance yet, and a
  running instance that has not reached the task. Anything else is final at once: a task
  found in any state, two instances, an instance that completed, failed, errored or was
  cancelled before the task, or a process or subject this deployment cannot read. At the
  deadline the last answer stands, so a task never reached is still an error, never a pass.
  Each retry emits `[:ash_enterprise, :journeys, :process_task, :wait]`, with the process,
  task and reason in its metadata.
  """

  require Ash.Query

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Automation.Occurrence
  alias AshEnterprise.Bpmn.{Definition, HumanTask, Instance}
  alias AshEnterprise.Journeys.Processes

  @every 250

  @doc """
  The state of task `task` of process `process` about `subject` (a record with an `id` and an
  `owning_business_unit_id`): `{:ok, %{state: :waiting | :completed, instance: id}}`, or
  `{:error, reason}`. Option `:since`, a `DateTime`: count only instances started then or later.
  """
  @spec state(String.t(), String.t(), map(), keyword()) ::
          {:ok, %{state: :waiting | :completed, instance: String.t()}} | {:error, String.t()}
  def state(process, task, subject, opts \\ []) do
    case observe(process, task, subject, opts) do
      {:moving, reason} -> {:error, reason}
      answer -> answer
    end
  end

  @doc """
  `state/4`, asked again every `:every` milliseconds (default #{@every}) while the process is
  still moving towards the task (see the moduledoc), until option `:deadline` (a
  `System.monotonic_time(:millisecond)` instant) passes. Takes `state/4`'s `:since` too.
  """
  @spec await(String.t(), String.t(), map(), keyword()) ::
          {:ok, %{state: :waiting | :completed, instance: String.t()}} | {:error, String.t()}
  def await(process, task, subject, opts) do
    deadline = Keyword.fetch!(opts, :deadline)

    case observe(process, task, subject, opts) do
      {:moving, reason} ->
        case deadline - System.monotonic_time(:millisecond) do
          left when left > 0 ->
            :telemetry.execute(
              [:ash_enterprise, :journeys, :process_task, :wait],
              %{left_ms: left},
              %{process: process, task: task, reason: reason}
            )

            Process.sleep(min(Keyword.get(opts, :every, @every), left))
            await(process, task, subject, opts)

          _passed ->
            {:error, reason}
        end

      answer ->
        answer
    end
  end

  defp observe(process, task, subject, opts) do
    with {:ok, _xml} <- registered(process),
         {:ok, tenant} <- tenant_of(subject),
         {:ok, instance} <- instance(process, subject, tenant, opts[:since]) do
      task_state(instance, task, tenant)
    end
  end

  @doc """
  Runs the trigger sweep of organization `tenant` now: the job the cron runs every minute
  (`AshBpmn.Triggers.CronSweep`), as Oban would run it. It starts what a recipe the tenant
  published asks for, from the events recorded since the last sweep, and nothing else.
  Answers `:ok` or raises.
  """
  @spec sweep!(String.t()) :: :ok
  def sweep!(tenant) do
    :ok = AshBpmn.Triggers.SweepWorker.perform(%Oban.Job{args: %{"tenant" => tenant}})
  end

  @doc "The organization `record` belongs to, through its owning business unit."
  @spec tenant_of(map()) :: {:ok, String.t()} | {:error, String.t()}
  def tenant_of(%{owning_business_unit_id: unit_id}) when is_binary(unit_id) do
    case Ash.get(BusinessUnit, unit_id, authorize?: false) do
      {:ok, %{organization_id: tenant}} -> {:ok, tenant}
      _other -> {:error, "the subject's business unit #{unit_id} does not read"}
    end
  end

  def tenant_of(subject),
    do: {:error, "#{inspect(subject, limit: 3)} has no business unit to find its organization by"}

  defp registered(process) do
    case Processes.process(process) do
      nil -> {:error, "the process registry knows no process #{process}"}
      xml -> {:ok, xml}
    end
  end

  @doc """
  Every instance of process `process` about `subject` (a record with an `id`) in organization
  `tenant`, found as `state/4` finds one, oldest first: under a definition with that key,
  with the subject, or an occurrence about it, as its subject. Options: `:since` and
  `:before` (`DateTime`s) count only instances started at or after `since` and strictly
  before `before`; `:status` only instances in that status. Read, never made.
  """
  @spec instances(String.t(), map(), String.t(), keyword()) :: [Instance.t()]
  def instances(process, %{id: subject_id}, tenant, opts \\ []) do
    definitions =
      Definition
      |> Ash.Query.filter(key == ^process)
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.id)

    # A process a recipe started from an occurrence has that occurrence as its subject,
    # and the occurrence names the record it is about.
    occurrences =
      Occurrence
      |> Ash.Query.filter(subject == ^to_string(subject_id))
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.id)

    Instance
    |> Ash.Query.filter(
      subject_id in ^[subject_id | occurrences] and definition_id in ^definitions
    )
    |> started_since(opts[:since])
    |> started_before(opts[:before])
    |> in_status(opts[:status])
    |> Ash.Query.sort(inserted_at: :asc, id: :asc)
    |> Ash.read!(authorize?: false, tenant: tenant)
  end

  defp instance(process, %{id: subject_id} = subject, tenant, since) do
    process
    |> instances(subject, tenant, since: since)
    |> case do
      [instance] ->
        {:ok, instance}

      # The sweep that starts it may still be running elsewhere.
      [] ->
        {:moving, "no #{process} instance is about #{subject_id}#{since_text(since)}"}

      instances ->
        {:error,
         "#{length(instances)} #{process} instances are about #{subject_id}#{since_text(since)}, not one"}
    end
  end

  defp started_since(query, nil), do: query
  defp started_since(query, since), do: Ash.Query.filter(query, inserted_at >= ^since)

  defp started_before(query, nil), do: query
  defp started_before(query, before), do: Ash.Query.filter(query, inserted_at < ^before)

  defp in_status(query, nil), do: query
  defp in_status(query, status), do: Ash.Query.filter(query, status == ^status)

  defp since_text(nil), do: ""
  defp since_text(since), do: " since #{DateTime.to_iso8601(since)}"

  defp task_state(instance, task, tenant) do
    instance_id = instance.id

    statuses =
      HumanTask
      |> Ash.Query.filter(instance_id == ^instance_id and node_id == ^task)
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.status)

    cond do
      Enum.any?(statuses, &(&1 in [:open, :claimed])) ->
        {:ok, %{state: :waiting, instance: instance_id}}

      statuses != [] and Enum.all?(statuses, &(&1 == :completed)) ->
        {:ok, %{state: :completed, instance: instance_id}}

      statuses != [] ->
        {:error, "task #{task} of instance #{instance_id} is #{inspect(statuses)}"}

      # Its advance may still be queued; an instance that stopped will not reach the task.
      instance.status == :running ->
        {:moving, "instance #{instance_id} is running and has not reached task #{task}"}

      true ->
        {:error, "instance #{instance_id} is #{instance.status} and has not reached task #{task}"}
    end
  end
end
