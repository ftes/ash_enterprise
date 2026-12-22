defmodule AshEnterprise.Execution.Missions.Rows do
  @moduledoc """
  Supplies the rows of the mission pages to the simple data layer, worked out for the person
  asking and in their language (`AshEnterprise.Execution.Missions.Board`):

    * `of: :missions`: the missions, those that wait for a person first
      (`AshEnterprise.Execution.MissionReading`). A read filtered on one id answers that
      mission alone, whether or not the list would hold it;
    * `of: :criteria`: the criteria of the mission the read is filtered on, or of the one
      criterion its id names (`AshEnterprise.Execution.MissionCriterion`), each with its review
      and whether the reader may accept or waive it;
    * `of: :events`: what happened in its newest run, from the run's trace
      (`AshEnterprise.Execution.MissionEvent`, `AshEnterprise.Execution.Entry`).

  Where the missions cannot be read the read fails. An empty list would say there are none.
  """

  use Ash.Resource.Preparation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshAgent.Mission.Review
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{CriterionReview, MissionCriterion, MissionEvent, MissionReading}
  alias AshEnterprise.Execution.Missions.{Board, Words}
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Provenance.Labels, as: People
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.ActionName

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

  defp rows(:criteria, query, opts, locale) do
    with {:ok, boards} <- one(about(query, :mission_id) || mission_of(about(query, :id)), opts),
         do: {:ok, Enum.flat_map(boards, &criteria(&1, opts, locale))}
  end

  defp rows(:events, query, opts, locale) do
    with {:ok, boards} <- one(about(query, :mission_id), opts),
         do: {:ok, Enum.flat_map(boards, &events(&1, opts, locale))}
  end

  # A criterion's row id is "<mission id>/<position>" (`criteria/3`).
  defp mission_of(id) when is_binary(id), do: id |> String.split("/", parts: 2) |> hd()
  defp mission_of(_no_id), do: nil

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
      goal: Words.said(mission.goal_item),
      standing: standing,
      standing_text: Words.standing(standing),
      waiting?: not is_nil(waits_for),
      waits_for: waits_for,
      criteria_count: Words.count(board.criteria),
      agent: ActionName.agent(board.labels[mission.agent_version_id], mission.agent_key, locale),
      approved: mission.approved_at,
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

  defp criteria(%{mission: mission, criteria: criteria}, opts, locale) do
    call = &call_by_tool(&1, locale)
    people = %{actor: opts[:actor], tenant: opts[:tenant], cache: %{}}
    may_review? = may_review?(mission, opts[:actor])

    for row <- criteria do
      open? = may_review? and not row.review_holds?

      %MissionCriterion{
        id: "#{mission.id}/#{row.position}",
        mission_id: mission.id,
        criterion: row.id,
        position: row.position,
        wording: Words.said(row.wording),
        state: row.state,
        counts_as: row.counts_as,
        mark: mark(row.counts_as),
        met?: met?(row.counts_as),
        why: row.why && Words.why(row.state, row.why),
        found: unless(row.why, do: Words.found(row, call)),
        check: Words.check(row.check),
        reviewed: Words.reviewed(row.review, row.review_holds?, reviewer(row.review, people)),
        acceptable: open? and Review.acceptable?(Atom.to_string(row.state)),
        waivable: open? and Review.waivable?(Atom.to_string(row.state))
      }
    end
  end

  defp met?(:met), do: true
  defp met?(:not_met), do: false
  defp met?(_not_known), do: nil

  defp reviewer(nil, _people), do: nil

  defp reviewer(review, people) do
    case People.user_label(review.reviewed_by["id"], people) do
      {:ok, label} -> label
      :not_recorded -> dgettext("provenance", "a person")
    end
  end

  # Whether to offer the reader a review: a person who holds the right to review
  # (`create` on `CriterionReview`, from the grants their context already holds) on an approved
  # mission they did not approve. Only an offer: the action checks it all again.
  defp may_review?(%{status: :approved, approved_by: approved_by}, actor) do
    context = ActorContext.for_actor(actor)
    grant = ActorContext.grant(context, CriterionReview, :create)

    is_binary(context.user_id) and not context.system? and is_nil(context.automation) and
      context.user_id != (approved_by || %{})["id"] and
      (grant.global? or grant.basic? or MapSet.size(grant.business_unit_ids) > 0)
  end

  defp may_review?(_not_approved, _actor), do: false

  defp call_by_tool(name, locale) do
    case ActionName.of_tool(name) do
      {resource, action} -> ActionName.say(resource, action, locale)
      nil -> nil
    end
  end

  # Settled either way is in force: that a criterion is not met is as much an answer as that
  # it is. `:none` is for one that no longer counts, and said on purpose: nil is unknown.
  # A waived criterion is not known: a waiver does not say it was met.
  defp mark(state) when state in [:met, :not_met], do: :admitted
  defp mark(:review), do: :proposed
  defp mark(:stale), do: :stale
  defp mark(:retired), do: :none
  defp mark(_unknown), do: :unknown

  # --- what happened in its run ----------------------------------------------------------------

  # The trace in words: a call with its attempts and what came of it, a turn of the model with
  # the call that answered it, the results it was given at once. No id, no module, no code.
  defp events(%{mission: mission, seen: {:run, run, _evidence}} = board, opts, locale) do
    agent = ActionName.agent(board.labels[run.agent_version_id], run.agent_key, locale)

    case Execution.trace(%{root_ref: "run:#{run.id}"}, opts) do
      {:ok, %{entries: entries, sources: sources}} ->
        entries
        |> said({run, agent}, locale)
        |> Kernel.++(more(sources, entries))
        |> Enum.with_index(fn row, at ->
          struct!(
            MissionEvent,
            Map.merge(row, %{id: "#{mission.id}/#{at}", mission_id: mission.id, position: at})
          )
        end)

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

  defp events(_no_run_to_see, _opts, _locale), do: []

  defp said(entries, ran, locale) do
    under = Enum.group_by(entries, & &1.parent_ref)

    calls =
      for %{source: :invocation, kind: :logical_operation} = call <- entries,
          into: MapSet.new(),
          do: call.source_ref

    entries
    |> Enum.reject(&(&1.parent_ref in calls))
    |> say(under, ran, locale, [])
  end

  defp say([], _under, _run, _locale, said), do: Enum.reverse(said)

  # A turn of the model and the call to the model that made it are one.
  defp say(
         [%{source: :model_call} = call, %{source: :step, kind: :proposal} = turn | rest],
         under,
         ran,
         locale,
         said
       ),
       do: say(rest, under, ran, locale, [turn(turn, call.status, locale) | said])

  defp say([%{source: :model_call} = call | rest], under, ran, locale, said),
    do: say(rest, under, ran, locale, [row(call, Words.turn([])) | said])

  defp say([%{source: :step, kind: :proposal} = turn | rest], under, ran, locale, said),
    do: say(rest, under, ran, locale, [turn(turn, turn.status, locale) | said])

  # What the calls returned goes to the model at once.
  defp say([%{source: :step} = step | rest], under, ran, locale, said) do
    if result?(step) do
      {results, rest} = Enum.split_while(rest, &(&1.source == :step and result?(&1)))
      say(rest, under, ran, locale, [row(step, Words.results(length(results) + 1)) | said])
    else
      say(rest, under, ran, locale, [row(step, Words.message()) | said])
    end
  end

  defp say(
         [%{source: :invocation, kind: :logical_operation} = call | rest],
         under,
         ran,
         locale,
         said
       ) do
    below = Map.get(under, call.source_ref, [])
    attempts = Enum.count(below, &(&1.kind == :attempt))
    effect? = Enum.any?(below, &(&1.kind == :effect and &1.status == :succeeded))
    label = target(call.definition_ref, locale)
    say(rest, under, ran, locale, [row(call, Words.call(label, attempts, effect?)) | said])
  end

  # The run is named by its agent's label, or its key.
  defp say([%{source: :run, source_ref: "run:" <> id} = entry | rest], under, ran, locale, said) do
    {run, agent} = ran

    why =
      if id == run.id and entry.status in [:failed, :cancelled], do: Words.ended(run.error_code)

    agent = if id == run.id, do: agent, else: gettext("another agent")
    say(rest, under, ran, locale, [row(entry, Words.run(agent, why)) | said])
  end

  defp say([%{source_ref: "source:" <> _} = entry | rest], under, ran, locale, said),
    do: say(rest, under, ran, locale, [row(entry, Words.unread()) | said])

  defp say([entry | rest], under, ran, locale, said),
    do: say(rest, under, ran, locale, [row(entry, Words.other(entry.kind)) | said])

  defp row(entry, what), do: %{at: entry.at, what: what, status: entry.status}

  defp turn(turn, status, locale) do
    calls =
      turn
      |> asked()
      |> Enum.map(&(call_by_tool(&1, locale) || gettext("a call this application does not know")))

    %{at: turn.at, what: Words.turn(calls), status: status}
  end

  # The step source (`AshEnterprise.ExecutionSources.Step`) writes a turn as "step <n>: model
  # turn calling <tool>, <tool>" and a result as "step <n>: tool result": structure, no content.
  defp asked(%{summary: summary}) when is_binary(summary) do
    case String.split(summary, " calling ", parts: 2) do
      [_turn, tools] -> String.split(tools, ", ")
      [_no_calls] -> []
    end
  end

  defp asked(_unrecorded), do: []

  defp result?(%{summary: summary}) when is_binary(summary),
    do: String.ends_with?(summary, ": tool result")

  defp result?(_unrecorded), do: false

  defp target(ref, locale) do
    case ActionName.of_target(ref) do
      {resource, action} -> ActionName.say(resource, action, locale)
      nil -> gettext("a call this application does not know")
    end
  end

  # A trace gives each source a page. A list that stops there says so.
  defp more(sources, entries) do
    if Enum.any?(sources, &(&1.status == :more)) do
      [
        %{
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
