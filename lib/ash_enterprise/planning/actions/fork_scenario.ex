defmodule AshEnterprise.Planning.Actions.ForkScenario do
  @moduledoc """
  `Candidate.fork_world`: asks for a plan under a new scenario, with the model version and
  the binding of one of the actor's own runs, and answers with the scenario's ref
  (`AshEnterprise.Worlds`). From a scenario it starts from their newest run in it, and from
  the live records from their newest operational one.

  The ref is made here and no argument names it. The run is a request like any other: a row
  labelled with its scenario, and with the run it is a copy of (`forked_from_run_id`,
  `forked_from_scenario_ref`), which no input names either. `from` is checked as the actor, so
  a scenario that does not exist, another organization's and somebody else's give one answer.
  It is their own run because asking for a plan seals it under the asker's erasure scope:
  somebody who never asked for one would have the scope opened, which is a live write.

  ## The solve

  The run's job (`AshEnterprise.Planning.RunWorker`) is enqueued in the same transaction, so
  there is never a copy nobody will solve, nor a job whose run was not written: the action is
  `transaction? true`. The job holds the run's id and nothing else. Which world it works in is
  the run row's, and every write it makes is stamped from that row
  (`AshEnterprise.Planning.Changes.StampExecutionContext`). It prepares the run as of a cutoff
  of its own, solves it when the solver is free, and checks what the solver proposes.
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias AshEnterprise.Planning.{Run, RunWorker}
  alias AshEnterprise.Worlds

  @impl true
  def run(input, _opts, context) do
    opts = Ash.Context.to_opts(context)

    with {:ok, run} <- source(Map.get(input.arguments, :from), opts),
         scenario_ref = Ash.UUID.generate(),
         {:ok, copy} <- request(run, scenario_ref, opts),
         {:ok, _job} <- RunWorker.enqueue(copy.id) do
      {:ok, Worlds.plan_ref(scenario_ref)}
    end
  end

  defp request(source, scenario_ref, opts) do
    Run
    |> Ash.Changeset.for_create(
      :request,
      %{
        binding_id: source.binding_id,
        model_version_id: source.model_version_id,
        world: :scenario,
        scenario_ref: scenario_ref
      },
      opts
    )
    |> Ash.Changeset.force_change_attributes(%{
      forked_from_run_id: source.id,
      forked_from_scenario_ref: source.scenario_ref
    })
    |> Ash.create()
  end

  defp source(nil, opts) do
    Run
    |> Ash.Query.for_read(:mine, %{}, Keyword.take(opts, [:actor, :tenant]))
    |> Ash.Query.filter(world == :operational)
    |> newest()
  end

  defp source(from, opts) do
    case Worlds.parse(from) do
      {:ok, world} ->
        actor = Keyword.fetch!(opts, :actor)

        world
        |> Worlds.runs(opts)
        |> Ash.Query.filter(owner_id == ^actor.id and owner_type == :user)
        |> newest()

      {:error, _reason} ->
        none()
    end
  end

  defp newest(query) do
    case query |> Ash.Query.limit(1) |> Ash.read_one() do
      {:ok, %Run{} = run} -> {:ok, run}
      {:ok, nil} -> none()
      {:error, error} -> {:error, error}
    end
  end

  defp none do
    {:error,
     Ash.Error.Action.InvalidArgument.exception(
       field: :from,
       message: "names no plan of yours to start from"
     )}
  end
end
