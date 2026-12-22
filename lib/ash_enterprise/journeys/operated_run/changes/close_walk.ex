defmodule AshEnterprise.Journeys.OperatedRun.Changes.CloseWalk do
  @moduledoc """
  Closes what a finished operated run's walk opened (`AshEnterprise.Journeys.OperatedRun`,
  action `close_walk`). The finish runs it once it has committed, as the same administrator
  persona, whatever the outcome.

  ## What it cancels

  An instance is the walk's when all of these hold, and only then:

    * it is in the run's tenant;
    * it runs a process the journey expects a task of (`expect task:`), under a definition
      with that key;
    * it is about the record the run bound as that task's subject, or about an occurrence
      of that record, as the proof finds it (`AshEnterprise.Journeys.ProcessTasks.instances/4`);
    * it started inside the run: at or after its begin and before its finish. A later run
      begins only after this one finished, so none of its instances is this run's; and an
      instance started after the finish (the same record offboarded again, by anyone) is
      not the walk's, however often the cleanup runs;
    * it is still `:running`.

  Each is cancelled through `AshBpmn.cancel_instance/2` as the run's administrator persona,
  with a reason naming the run's id, when that persona's own grants allow the instance's
  `cancel` (`Ash.can/3`). The cancel closes its open tasks and records who cancelled it and
  why on its `:instance_cancelled` event.

  What it cannot tell is never taken as safe to cancel. A run not finished, an actor other
  than its administrator persona, a journey this deployment no longer runs operated, a run
  with no begin, or a task subject the run bound to no account that reads: nothing is
  cancelled for it. The last two are added to the run's reasons, so the instance left
  running is named.

  ## Why the runner's cleanup, not a declared step

  The journey is what a person does to offboard someone, and what its approved run proved.
  Cancelling the review the deactivation caused is not part of offboarding anyone, and a
  declared step for it would say it was. It would also change the journey's IR and its
  approved hash, so every approval and recorded run would move, and the deployment could not
  prove it the way it proves the other steps: a cancel is engine work, not a row action of a
  surface. So the cleanup belongs to the runner, after the verdict: the journey's hash does
  not move.

  ## What a failure does

  The cancels run before this action's own transaction, each in its own, and after the
  finish committed its outcome, proof and evidence. A cancel the persona's grants refuse, or
  that fails, adds a reason to the run (`reasons`) and nothing else: it never changes the
  outcome, and it is never evidence. The run's other cancels still run. Running it again
  cancels what is still running, and adds a reason only once.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Journeys.{OperatedProof, OperatedRun, OperatedTenant, ProcessTasks}

  @impl true
  def change(changeset, _opts, context) do
    changeset
    |> Ash.Changeset.before_transaction(&close(&1, context.actor))
    |> Ash.Changeset.before_action(&report(&1, context.actor))
  end

  # Outside the transaction: each cancel commits on its own, and one that fails rolls back
  # nothing of this run.
  defp close(changeset, actor) do
    run = changeset.data

    case closable(run, actor) do
      :ok ->
        {instances, unclosed} = walk(run)
        failed = Enum.flat_map(instances, &cancel(&1, run, actor))
        Ash.Changeset.set_context(changeset, %{close_walk: unclosed ++ failed})

      {:error, _message} ->
        changeset
    end
  end

  defp report(changeset, actor) do
    run = changeset.data

    case closable(run, actor) do
      {:error, message} ->
        Ash.Changeset.add_error(changeset, message: message)

      :ok ->
        case changeset.context[:close_walk] || [] do
          [] ->
            changeset

          reasons ->
            Ash.Changeset.force_change_attribute(
              changeset,
              :reasons,
              Enum.uniq((run.reasons || []) ++ reasons)
            )
        end
    end
  end

  defp closable(run, actor) do
    cond do
      run.finished_at == nil ->
        {:error, "run #{run.id} is still open; what its walk opened is closed once it finishes"}

      actor == nil or Map.get(actor, :id) != OperatedRun.administrator(run) ->
        {:error, "what a run's walk opened is closed by the administrator persona that began it"}

      true ->
        :ok
    end
  end

  # The instances the walk started, and a reason for each task whose instances cannot be
  # told apart from anyone else's.
  defp walk(%{begun_at: %DateTime{}, organization_id: tenant} = run) when is_binary(tenant) do
    case Map.fetch(OperatedTenant.journeys(), run.journey) do
      {:ok, %{ir: ir}} ->
        ir
        |> OperatedProof.expected_tasks()
        |> Enum.map(fn {_step, task} -> {task["process"], task["subject"]} end)
        |> Enum.uniq()
        |> Enum.reduce({[], []}, fn {process, subject}, {instances, unclosed} ->
          {found, missing} = task_instances(run, process, subject)
          {instances ++ found, unclosed ++ missing}
        end)

      :error ->
        {[], []}
    end
  end

  defp walk(_run), do: {[], []}

  defp task_instances(run, process, subject) do
    case subject(run, subject) do
      {:ok, record} ->
        found =
          ProcessTasks.instances(process, record, run.organization_id,
            since: run.begun_at,
            before: run.finished_at,
            status: :running
          )

        {Enum.map(found, &{process, &1}), []}

      :error ->
        {[],
         [
           "closing the walk: no #{process} instance was cancelled, because the run bound " <>
             "#{subject} to no account this deployment reads"
         ]}
    end
  end

  defp subject(run, binding) do
    with id when is_binary(id) <- Map.get(run.bindings || %{}, binding),
         {:ok, %User{} = user} <- Ash.get(User, id, authorize?: false) do
      {:ok, user}
    else
      _missing -> :error
    end
  end

  defp cancel({process, instance}, run, actor) do
    tenant = run.organization_id

    case Ash.can({instance, :cancel}, actor, tenant: tenant, return_forbidden_error?: false) do
      {:ok, true} ->
        case AshBpmn.cancel_instance(instance,
               actor: actor,
               tenant: tenant,
               reason: "operated run #{run.id} closes what its walk opened"
             ) do
          {:ok, _cancelled} -> []
          {:error, error} -> [unclosed(process, instance, "its cancel failed: #{message(error)}")]
        end

      {:error, error} ->
        [unclosed(process, instance, "its cancel could not be authorized: #{message(error)}")]

      _refused ->
        [unclosed(process, instance, "the administrator persona may not cancel it")]
    end
  end

  defp unclosed(process, instance, why),
    do: "closing the walk: #{process} instance #{instance.id} was left running, because #{why}"

  defp message(%{__exception__: true} = error), do: Exception.message(error)
  defp message(error), do: inspect(error)
end
