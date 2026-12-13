defmodule AshEnterprise.Planning.Actions.ForkScenario do
  @moduledoc """
  `Candidate.fork_world`: asks for a plan under a new scenario, with the model version and
  the binding of one of the actor's own runs, and answers with the scenario's ref
  (`AshEnterprise.Worlds`). From a scenario it starts from their newest run in it, and from
  the live records from their newest operational one.

  The ref is made here and no argument names it. The run is a request like any other: a row
  labelled with its scenario, which nothing has solved yet. `from` is checked as the actor, so
  a scenario that does not exist, another organization's and somebody else's give one answer.
  It is their own run because asking for a plan seals it under the asker's erasure scope:
  somebody who never asked for one would have the scope opened, which is a live write.
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias AshEnterprise.{Planning, Worlds}
  alias AshEnterprise.Planning.Run

  @impl true
  def run(input, _opts, context) do
    opts = Ash.Context.to_opts(context)

    with {:ok, run} <- source(Map.get(input.arguments, :from), opts),
         scenario_ref = Ash.UUID.generate(),
         {:ok, _run} <-
           Planning.request_planning_run(
             %{
               binding_id: run.binding_id,
               model_version_id: run.model_version_id,
               world: :scenario,
               scenario_ref: scenario_ref
             },
             opts
           ) do
      {:ok, Worlds.plan_ref(scenario_ref)}
    end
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
