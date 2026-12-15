defmodule AshEnterprise.Execution.Missions.Rows do
  @moduledoc """
  Supplies the rows of the mission pages to the simple data layer, worked out for the person
  asking and in their language (`AshEnterprise.Execution.Missions.Board`):

    * `of: :missions`: the missions, those that wait for a person first
      (`AshEnterprise.Execution.MissionReading`). A read filtered on one id answers that
      mission alone, whether or not the list would hold it;
    * `of: :criteria`: the criteria of the mission the read is filtered on
      (`AshEnterprise.Execution.MissionCriterion`);
    * `of: :events`: what happened in its newest run, from the run's trace
      (`AshEnterprise.Execution.MissionEvent`, `AshEnterprise.Execution.Entry`).

  Where the missions cannot be read the read fails. An empty list would say there are none.
  """

  use Ash.Resource.Preparation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{MissionCriterion, MissionEvent, MissionReading}
  alias AshEnterprise.Execution.Missions.{Board, Words}
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Surfaces

  @impl true
  def prepare(query, opts, context) do
    Ash.Query.before_action(query, fn query ->
      asked = [actor: context.actor, tenant: query.tenant || context.tenant]
      locale = Labels.locale(context.actor)

      AshEnterpriseWeb.Gettext
      |> Gettext.with_locale(locale, fn -> rows(opts[:of], query, asked, locale) end)
      |> answer(query)
    end)
  end

  defp answer({:ok, rows}, query), do: Ash.DataLayer.Simple.set_data(query, rows)
  defp answer({:error, error}, query), do: Ash.Query.add_error(query, error)

  defp rows(:missions, query, opts, locale) do
    case about(query, :id) do
      nil ->
        with {:ok, boards, more?} <- Board.list(opts) do
          {:ok,
           boards
           |> Enum.map(&mission(&1, opts[:actor], locale))
           |> Enum.sort_by(&(not &1.waiting?))
           |> Enum.with_index(fn row, at -> %{row | position: at, more?: more?} end)}
        end

      id ->
        with {:ok, boards} <- one(id, opts),
             do: {:ok, Enum.map(boards, &mission(&1, opts[:actor], locale))}
    end
  end

  defp rows(:criteria, query, opts, _locale) do
    with {:ok, boards} <- one(about(query, :mission_id), opts),
         do: {:ok, Enum.flat_map(boards, &criteria/1)}
  end

  defp rows(:events, query, opts, _locale) do
    with {:ok, boards} <- one(about(query, :mission_id), opts),
         do: {:ok, Enum.flat_map(boards, &events(&1, opts))}
  end

  defp about(query, field) do
    case Ash.Filter.fetch_simple_equality_predicate(query.filter, field) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  # One that is not there and one the reader may not read are the same: no row.
  defp one(id, opts) do
    case Board.one(id, opts) do
      {:ok, board} -> {:ok, [board]}
      {:error, :not_found} -> {:ok, []}
      {:error, error} -> {:error, error}
    end
  end

  # --- a mission -------------------------------------------------------------------------------

  defp mission(%{mission: mission, standing: standing} = board, actor, locale) do
    waits_for = Words.waits_for(standing, board.reading)
    hidden = hidden(board)

    %MissionReading{
      id: mission.id,
      goal: mission.goal_item,
      standing: standing,
      standing_text: Words.standing(standing),
      waiting?: not is_nil(waits_for),
      waits_for: waits_for,
      criteria_count: Words.count(board.criteria),
      agent: mission.agent_key,
      approved: approved(mission, locale),
      limits: limits(mission),
      started_at: started_at(board.seen),
      defined_at: mission.created_on,
      run_id: run_id(board.seen),
      hidden: hidden,
      hidden?: not is_nil(hidden),
      href: "/app/missions/#{mission.id}",
      run_href: run_href(board.seen, actor),
      position: 0,
      more?: false
    }
  end

  defp approved(%{approved_at: %DateTime{} = at}, locale), do: LocalTime.stamp(at, locale)
  defp approved(_not_approved, _locale), do: nil

  # The envelope a person approved, each limit with what it counts.
  defp limits(mission) do
    [
      {mission.max_prompt_tokens, &gettext("%{n} tokens in", n: &1)},
      {mission.max_output_tokens, &gettext("%{n} tokens out", n: &1)},
      {mission.max_tool_calls, &ngettext("1 tool call", "%{count} tool calls", &1)},
      {mission.deadline && ceil(mission.deadline / 60),
       &ngettext("1 minute", "%{count} minutes", &1)}
    ]
    |> Enum.flat_map(fn {limit, say} -> if is_integer(limit), do: [say.(limit)], else: [] end)
    |> case do
      [] -> nil
      limits -> Enum.join(limits, ", ")
    end
  end

  defp started_at({:run, run, _evidence}), do: run.created_on
  defp started_at(_no_run_to_see), do: nil

  defp run_id({:run, run, _evidence}), do: run.id
  defp run_id(_no_run_to_see), do: nil

  # The explorer is not open to everyone who may read a mission.
  defp run_href({:run, run, _evidence}, actor) do
    if Surfaces.open?(Surfaces.fetch!(:explorer), actor),
      do: "/app/explorer?" <> URI.encode_query(root: "run:#{run.id}")
  end

  defp run_href(_no_run_to_see, _actor), do: nil

  defp hidden(%{seen: :hidden}),
    do:
      gettext("You may not see the newest run of this mission, so nothing it came to is counted.")

  defp hidden(%{seen: {:run, _run, :hidden}}) do
    gettext(
      "You may not see every step and call of the run, so a verdict that rests on them is not counted."
    )
  end

  defp hidden(_seen), do: nil

  # --- its criteria ----------------------------------------------------------------------------

  defp criteria(%{mission: mission, criteria: criteria}) do
    for row <- criteria do
      %MissionCriterion{
        id: "#{mission.id}/#{row.position}",
        mission_id: mission.id,
        criterion: row.id,
        position: row.position,
        wording: row.wording,
        state: row.state,
        mark: mark(row.state),
        met?: row.met?,
        why: Words.why(row.state, row.why),
        check: Words.check(row.check),
        recorded: if(row.recorded != [], do: Enum.join(row.recorded, "\n"))
      }
    end
  end

  # Settled either way is in force: that a criterion is not met is as much an answer as that
  # it is. `:none` is for one that no longer counts, and said on purpose: nil is unknown.
  defp mark(state) when state in [:met, :not_met], do: :admitted
  defp mark(:review), do: :proposed
  defp mark(:stale), do: :stale
  defp mark(:retired), do: :none
  defp mark(_unknown), do: :unknown

  # --- what happened in its run ----------------------------------------------------------------

  defp events(%{mission: mission, seen: {:run, run, _evidence}}, opts) do
    case Execution.trace(%{root_ref: "run:#{run.id}"}, opts) do
      {:ok, %{entries: entries, sources: sources}} ->
        entries
        |> Enum.map(&event(&1, mission))
        |> Kernel.++(more(sources, entries, mission))
        |> Enum.with_index(fn row, at -> %{row | id: "#{mission.id}/#{at}", position: at} end)

      {:error, _error} ->
        [
          struct!(MissionEvent,
            id: "#{mission.id}/0",
            mission_id: mission.id,
            position: 0,
            at: DateTime.utc_now(),
            what: gettext("What happened in the run could not be read."),
            status: :uncertain
          )
        ]
    end
  end

  defp events(_no_run_to_see, _opts), do: []

  defp event(entry, mission) do
    %MissionEvent{
      mission_id: mission.id,
      at: entry.at,
      what: Words.event(entry),
      status: entry.status,
      recorded: entry.summary
    }
  end

  # A trace gives each source a page. A list that stops there says so.
  defp more(sources, entries, mission) do
    if Enum.any?(sources, &(&1.status == :more)) do
      [
        %MissionEvent{
          mission_id: mission.id,
          at: entries |> List.last() |> Map.fetch!(:at),
          what: gettext("More happened than is listed here."),
          status: :uncertain
        }
      ]
    else
      []
    end
  end
end
