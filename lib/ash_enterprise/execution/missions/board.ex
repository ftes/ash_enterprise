defmodule AshEnterprise.Execution.Missions.Board do
  @moduledoc """
  The missions a person may read, each with what its newest run came to
  (`AshEnterprise.Execution.Missions.Reading`).

  ## Whose reading it is

  Missions and runs are read **as `:actor`, in `:tenant`**, through their own read actions and
  policies. What is there is then compared with what the reader may read, by id and without
  authorization, as `AshEnterprise.Execution.RunReadings` does, so that

    * a run the reader may not see is `:hidden`, and never "no run was started";
    * a verdict that rests on steps, calls or child runs the reader may not see is not shown
      to them as a pass or as a failure.

  Nothing but those two facts leaves here. A person is shown the calls made for them without a
  grant to read calls, as `RunReadings` and the assistant do. The audit rows a check also reads
  are not compared: they say again what the run's own calls did.

  The label of each agent version a mission or its run pins (`AshAgent.Agent`'s `label`) is
  read as the reader too, so a person who may not read a version is shown its key instead.

  A read that fails is said to have failed (`:unread`). It does not make the mission look as if
  nothing had happened.

  ## Its reviews

  The reviews of each mission's criteria (`AshEnterprise.Execution.CriterionReview`, ADR 0099)
  are part of the mission's account: whoever may read the mission reads them, so they are read
  by mission id, without authorization, like the comparison above. Who made one is named on the
  page only as far as the reader may read that person
  (`AshEnterprise.Provenance.Labels.user_label/2`).

  ## Which run

  The newest one started under the mission, which is the one its criteria are judged on now. A
  shadow run stands beside live work and changes nothing, so it is not a mission's answer.
  The newest run is taken before asking who may read it: an older one is never shown as if it
  were the newest.

  ## What it costs

  A fixed number of queries for any number of missions. `list/1` takes the newest `bound/0`.
  The cases of a quality suite are missions too, one per case and run of the suite
  (`AshEnterprise.Quality.Changes.StartCases`). They are read where the suite is, and left out
  of the list; `one/2` reads any mission.
  """

  require Ash.Query
  require Logger

  alias AshEnterprise.Execution.{
    AgentVersion,
    CriterionReview,
    Invocation,
    Mission,
    Run,
    RunReadings,
    Step
  }

  alias AshEnterprise.Execution.Missions.Reading

  @bound 100

  # How a suite names the missions of its cases.
  @suite_case "quality:"

  @active [:queued, :running, :waiting]

  # Nothing sealed.
  @run_fields [
    :id,
    :agent_key,
    :agent_version_id,
    :mission_id,
    :status,
    :blocked_on,
    :error_code,
    :verdict,
    :created_on
  ]

  @type t :: %{
          mission: Ash.Resource.record(),
          seen: Reading.seen(),
          reading: AshAgent.Run.Reading.t() | nil,
          criteria: [Reading.row()],
          reviews: [Ash.Resource.record()],
          standing: atom(),
          labels: %{optional(String.t()) => String.t()}
        }

  @doc "The most missions `list/1` reads."
  @spec bound() :: pos_integer()
  def bound, do: @bound

  @doc """
  The newest missions `opts[:actor]` may read in `opts[:tenant]`, newest first, and whether
  there are more.
  """
  @spec list(keyword()) :: {:ok, [t()], boolean()} | {:error, term()}
  def list(opts) do
    Mission
    |> Ash.Query.filter(not string_starts_with(goal_item, ^@suite_case))
    |> Ash.Query.sort(created_on: :desc, id: :desc)
    |> Ash.Query.limit(@bound + 1)
    |> missions(opts)
    |> case do
      {:ok, missions} ->
        {shown, beyond} = Enum.split(missions, @bound)
        {:ok, boards(shown, opts), beyond != []}

      {:error, error} ->
        {:error, error}
    end
  end

  @doc "The mission `id`, where `opts[:actor]` may read it."
  @spec one(String.t(), keyword()) :: {:ok, t()} | {:error, :not_found | term()}
  def one(id, opts) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, [mission]} <- Mission |> Ash.Query.filter(id == ^id) |> missions(opts) do
      [board] = boards([mission], opts)
      {:ok, board}
    else
      {:error, error} -> {:error, error}
      _no_such_mission -> {:error, :not_found}
    end
  end

  defp reviews(ids, opts) do
    CriterionReview
    |> Ash.Query.filter(mission_id in ^ids)
    |> Ash.read!(authorize?: false, tenant: opts[:tenant])
    |> Enum.group_by(& &1.mission_id)
  end

  # A person in no tenant: every mission is some tenant's, so there is nothing to ask.
  defp missions(query, opts) do
    if opts[:tenant] do
      query |> Ash.Query.for_read(:read, %{}, as(opts)) |> Ash.read()
    else
      {:ok, []}
    end
  end

  defp boards([], _opts), do: []

  defp boards(missions, opts) do
    seen = seen(Enum.map(missions, & &1.id), opts)
    readings = readings(seen, opts)
    labels = labels(missions, seen, opts)
    reviews = reviews(Enum.map(missions, & &1.id), opts)

    for mission <- missions do
      run = Map.get(seen, mission.id, :none)
      reading = reading(run, readings)
      its_reviews = Map.get(reviews, mission.id, [])

      %{
        mission: mission,
        seen: run,
        reading: reading,
        criteria: Reading.criteria(mission, run, its_reviews),
        reviews: its_reviews,
        standing: Reading.standing(mission, run, reading, its_reviews),
        labels: labels
      }
    end
  end

  defp reading({:run, %{id: id}, _evidence}, readings), do: readings[id]
  defp reading(_no_run_to_see, _readings), do: nil

  # --- the newest run of each, as the reader may see it --------------------------------------

  # By mission id. One with no run has no entry, and where the runs could not be read every
  # mission has one that says so.
  defp seen(ids, opts) do
    with {:ok, newest} <- newest(ids, opts),
         {:ok, runs} <- rows(Run, [id: [in: Enum.map(newest, & &1.id)]], @run_fields, as(opts)) do
      runs = Map.new(runs, &{&1.id, &1})
      hidden = hidden(Map.keys(runs), opts)
      Map.new(newest, &{&1.mission_id, sight(&1.id, runs, hidden)})
    else
      {:error, error} ->
        failed("the runs of the missions", error)
        Map.new(ids, &{&1, :unread})
    end
  end

  defp sight(id, runs, hidden) do
    case runs do
      %{^id => run} -> {:run, run, evidence(id, hidden)}
      _may_not_be_read -> :hidden
    end
  end

  defp evidence(_id, :unread), do: :unread
  defp evidence(id, hidden), do: if(id in hidden, do: :hidden, else: :seen)

  # A child run has no mission of its own: its parent's answer is the mission's.
  defp newest(ids, opts) do
    Run
    |> Ash.Query.for_read(:read, %{}, there(opts))
    |> Ash.Query.filter(mission_id in ^ids and mode != :shadow and is_nil(parent_run_id))
    |> Ash.Query.distinct([:mission_id])
    |> Ash.Query.distinct_sort(created_on: :desc, id: :desc)
    |> Ash.Query.select([:id, :mission_id])
    |> Ash.read()
  end

  # The runs among `ids` with a step, a call or a child run the reader may not see.
  defp hidden([], _opts), do: MapSet.new()

  defp hidden(ids, opts) do
    tree = [or: [[id: [in: ids]], [root_run_id: [in: ids]]]]

    with {:ok, all} <- rows(Run, tree, [:id, :root_run_id], there(opts)),
         roots = Map.new(all, &{&1.id, &1.root_run_id || &1.id}),
         of_tree = [run_id: [in: Map.keys(roots)]],
         {:ok, runs} <- rows(Run, tree, [:id], as(opts)),
         {:ok, all_steps} <- rows(Step, of_tree, [:id, :run_id], there(opts)),
         {:ok, steps} <- rows(Step, of_tree, [:id], as(opts)),
         {:ok, all_calls} <- rows(Invocation, of_tree, [:id, :run_id, :owner_id], there(opts)),
         {:ok, calls} <- rows(Invocation, of_tree, [:id], as(opts)) do
      reader = owner(opts[:actor])
      own = Enum.filter(all_calls, &(reader != nil and &1.owner_id == reader))

      unseen =
        Enum.map(beyond(all, runs), & &1.id) ++
          Enum.map(beyond(all_steps, steps) ++ beyond(all_calls, calls ++ own), & &1.run_id)

      MapSet.new(unseen, &roots[&1])
    else
      {:error, error} ->
        failed("what the verdicts of the missions rest on", error)
        :unread
    end
  end

  defp beyond(all, read) do
    read = MapSet.new(read, & &1.id)
    Enum.reject(all, &(&1.id in read))
  end

  defp readings(seen, opts) do
    active =
      for {_mission, {:run, %{status: status, id: id}, _}} <- seen, status in @active, do: id

    case active != [] && RunReadings.read(active, as(opts) |> Keyword.take([:actor, :tenant])) do
      false ->
        %{}

      {:ok, readings} ->
        readings

      {:error, error} ->
        failed("how the runs of the missions are doing", error)
        %{}
    end
  end

  # The label of each agent version the missions and their runs pin, by version id, where the
  # reader may read the version and it declares one. A version left out is named by its key.
  defp labels(missions, seen, opts) do
    ids =
      Enum.map(missions, & &1.agent_version_id) ++
        for({_mission, {:run, run, _evidence}} <- seen, do: run.agent_version_id)

    case rows(AgentVersion, [id: [in: Enum.uniq(ids)]], [:id, :label], as(opts)) do
      {:ok, versions} ->
        for %{label: label} = version <- versions,
            is_binary(label),
            into: %{},
            do: {version.id, label}

      {:error, error} ->
        failed("the labels of the agents", error)
        %{}
    end
  end

  # --- reads -----------------------------------------------------------------------------------

  defp rows(resource, filter, fields, opts) do
    resource
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(^filter)
    |> Ash.Query.select(fields)
    |> Ash.read()
  end

  defp as(opts), do: [actor: opts[:actor], tenant: opts[:tenant], authorize?: true]

  # Ids and whose they are: never what a row holds.
  defp there(opts), do: [tenant: opts[:tenant], authorize?: false]

  defp owner(%{id: id}) when is_binary(id), do: id
  defp owner(_machinery), do: nil

  # What failed is for the operator's log: the reader is told only that it did.
  defp failed(what, error),
    do: Logger.error("Missions: #{what} could not be read: #{Exception.message(error)}")
end
