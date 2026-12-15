defmodule AshEnterprise.Execution.Missions.Reading do
  @moduledoc """
  What a mission's criteria come to, and where the mission stands (ADR 0089): a pure reading
  of the mission and of its newest run, as far as the reader may see them.

  `AshEnterprise.Execution.Missions.Board` gathers the facts as the person asking. This reads
  nothing and decides nothing.

  ## The run it is given

  | `seen` | Means |
  |---|---|
  | `:none` | no run was started under the mission |
  | `:hidden` | there is one, and the reader may not read it |
  | `:unread` | it could not be read |
  | `{:run, run, :seen}` | the run, and all that its verdict rests on, may be read |
  | `{:run, run, :hidden}` | the run may be read, and some of its steps, calls or child runs may not |
  | `{:run, run, :unread}` | the run was read, and what its verdict rests on could not be |

  ## Unknown never passes

  A criterion is `:met` or `:not_met` only where one current verdict on it says so and the
  reader may see what it rests on. Everything else keeps its own word and its reason (`why`):

  | `state` | When |
  |---|---|
  | `:review` | the check proposes, and a person decides |
  | `:stale` | the verdict was taken over other criteria, or on an answer the run went on from |
  | `:retired` | the criterion no longer counts |
  | `:unknown` | there is no verdict, it could not be read, the criterion was not measured, its check did not settle it, or what it rests on is hidden |

  A person who accepts a run's result ends the run. That does not say a criterion was met, so
  it changes none of them: the mission is then `:accepted`, and its count stays as it was.
  """

  alias AshAgent.Mission.{Approval, Verdict}

  @type seen :: :none | :hidden | :unread | {:run, map(), :seen | :hidden | :unread}

  @states [:met, :not_met, :review, :stale, :unknown, :retired]

  @reasons [
    :no_run,
    :no_verdict,
    :unread,
    :not_checked_yet,
    :not_reached,
    :not_measured,
    :not_settled,
    :two_verdicts,
    :run_hidden,
    :evidence_hidden,
    :criteria_changed,
    :went_on
  ]

  @standings [
    :needs_approval,
    :approval_lapsed,
    :not_started,
    :at_work,
    :waiting,
    :paused,
    :stalled,
    :met,
    :accepted,
    :not_met,
    :ended_unknown,
    :failed,
    :cancelled,
    :hidden,
    :not_known,
    :retired
  ]

  @checks [:observed, :journey, :judged]

  @type row :: %{
          id: String.t(),
          position: non_neg_integer(),
          wording: String.t() | nil,
          check: :observed | :journey | :judged,
          state: atom(),
          met?: boolean() | nil,
          why: atom() | nil,
          recorded: [String.t()],
          observe: [map()]
        }

  @doc "Every state a criterion can be in."
  @spec states() :: [atom()]
  def states, do: @states

  @doc "Every reason a criterion's state can have."
  @spec reasons() :: [atom()]
  def reasons, do: @reasons

  @doc "Every place a mission can stand."
  @spec standings() :: [atom()]
  def standings, do: @standings

  @doc "How a criterion can be checked."
  @spec checks() :: [atom()]
  def checks, do: @checks

  @doc "The mission's criteria in their order, each with what is known of it."
  @spec criteria(map(), seen()) :: [row()]
  def criteria(mission, seen) do
    for {criterion, position} <- Enum.with_index(mission.criteria || []) do
      check = check(criterion)
      {state, why, recorded} = judge(criterion, check, mission, seen)

      %{
        id: to_string(criterion["id"]),
        position: position,
        wording: wording(criterion),
        check: check,
        state: state,
        met?: met?(state),
        why: why,
        recorded: recorded,
        observe: observations(criterion)
      }
    end
  end

  defp observations(%{"observe" => observe}) when is_list(observe),
    do: Enum.filter(observe, &is_map/1)

  defp observations(_none), do: []

  defp met?(:met), do: true
  defp met?(:not_met), do: false
  defp met?(_not_settled), do: nil

  defp wording(criterion), do: criterion["wording"] || criterion["text"] || criterion["id"]

  # As `AshEnterprise.Execution.Missions.DoneCondition` divides them.
  defp check(%{"journey" => journey}) when is_binary(journey), do: :journey
  defp check(%{"observe" => observe}) when is_list(observe), do: :observed
  defp check(_judged), do: :judged

  defp judge(_criterion, _check, _mission, :none), do: unknown(:no_run)
  defp judge(_criterion, _check, _mission, :hidden), do: unknown(:run_hidden)
  defp judge(_criterion, _check, _mission, :unread), do: unknown(:unread)

  # A journey is proved by its own approved run, and the others by the mission's.
  defp judge(criterion, check, mission, {:run, run, evidence}) do
    case {evidence, check} do
      {_any, :journey} -> recorded(criterion, mission, run)
      {:seen, _run} -> recorded(criterion, mission, run)
      {:hidden, _run} -> unless_unmeasured(recorded(criterion, mission, run), :evidence_hidden)
      {_unread, _run} -> unknown(:unread)
    end
  end

  # What is hidden is what a verdict rests on: where there is none, that is the reason.
  defp unless_unmeasured({:unknown, why, _} = read, _hidden)
       when why in [:no_verdict, :not_checked_yet, :not_reached, :not_measured],
       do: read

  defp unless_unmeasured(_read, hidden), do: unknown(hidden)

  defp recorded(_criterion, _mission, %{verdict: nil} = run),
    do: unknown(if(ended?(run), do: :no_verdict, else: :not_checked_yet))

  defp recorded(criterion, mission, %{verdict: %{"criteria" => entries} = verdict} = run)
       when is_list(entries) do
    case Enum.filter(entries, &(is_map(&1) and &1["id"] == criterion["id"])) do
      [entry] ->
        entry(entry, criterion, mission, verdict, run)

      [] ->
        unknown(if(Verdict.failed(maps(entries)) == [], do: :not_measured, else: :not_reached))

      _several ->
        unknown(:two_verdicts)
    end
  end

  defp recorded(_criterion, _mission, _unreadable), do: unknown(:unread)

  defp maps(entries), do: Enum.filter(entries, &is_map/1)

  defp entry(entry, criterion, mission, verdict, run) do
    said = reasons(entry["reasons"])

    cond do
      is_nil(entry["verdict"]) -> unknown(:no_verdict)
      entry["verdict"] not in Verdict.verdicts() -> unknown(:unread)
      verdict["criteria_lock"] != mission.criteria_lock -> {:stale, :criteria_changed, said}
      entry["version"] != criterion["version"] -> {:stale, :criteria_changed, said}
      not last_act?(run) -> {:stale, :went_on, said}
      true -> settled(Verdict.normal(entry["verdict"]), said)
    end
  end

  defp settled("met", said), do: {:met, nil, said}
  defp settled("not_met", said), do: {:not_met, nil, said}
  defp settled("review", said), do: {:review, nil, said}
  defp settled("retired", said), do: {:retired, nil, said}
  defp settled(_insufficient, said), do: {:unknown, :not_settled, said}

  defp unknown(why), do: {:unknown, why, []}

  defp reasons(reasons), do: reasons |> List.wrap() |> Enum.filter(&is_binary/1)

  defp ended?(%{status: status}), do: status in [:completed, :failed, :cancelled]

  # Whether the verdict is about the answer the run stands on: the check was the last thing
  # it did, or a person decided on it. A repair turn, and a run that ended some other way,
  # come after the check.
  defp last_act?(%{status: :completed}), do: true
  defp last_act?(%{status: :waiting, blocked_on: :review}), do: true

  defp last_act?(%{status: :failed, error_code: code}),
    do: code in ["criteria_not_met", "verdict_rejected"]

  defp last_act?(_went_on), do: false

  @doc """
  How many criteria are in each state, `of` those that count: a retired one is in none.
  """
  @spec count([row()]) :: %{
          required(:of) => non_neg_integer(),
          optional(atom()) => non_neg_integer()
        }
  def count(rows) do
    counted = Enum.reject(rows, &(&1.state == :retired))
    by = Enum.frequencies_by(counted, & &1.state)

    @states
    |> List.delete(:retired)
    |> Map.new(&{&1, Map.get(by, &1, 0)})
    |> Map.put(:of, length(counted))
  end

  @doc "Whether every criterion that counts is met. A mission with none is not."
  @spec all_met?([row()]) :: boolean()
  def all_met?(rows) do
    count = count(rows)
    count.of > 0 and count.met == count.of
  end

  @doc """
  Where the mission stands. `reading` is its run's (`AshAgent.Run.Reading`) while the run has
  not ended, or nil where there is none.
  """
  @spec standing(map(), seen(), AshAgent.Run.Reading.t() | nil) :: atom()
  def standing(%{status: :retired}, _seen, _reading), do: :retired
  def standing(%{status: :draft}, _seen, _reading), do: :needs_approval

  def standing(mission, seen, reading) do
    cond do
      lapsed?(mission) -> :approval_lapsed
      seen == :none -> :not_started
      seen == :hidden -> :hidden
      seen == :unread -> :not_known
      true -> of_run(elem(seen, 1), mission, seen, reading)
    end
  end

  # A mission read without what its approval bound is not told apart from one that holds.
  defp lapsed?(%{approval_digest: _} = mission), do: not Approval.current?(mission)
  defp lapsed?(_mission), do: false

  defp of_run(%{status: :cancelled}, _mission, _seen, _reading), do: :cancelled

  defp of_run(%{status: :failed} = run, mission, seen, _reading) do
    rows = criteria(mission, seen)
    if last_act?(run) and Enum.any?(rows, &(&1.state == :not_met)), do: :not_met, else: :failed
  end

  defp of_run(%{status: :completed} = run, mission, seen, _reading) do
    cond do
      mission |> criteria(seen) |> all_met?() -> :met
      match?(%{"decision" => %{"decision" => "accept"}}, run.verdict) -> :accepted
      true -> :ended_unknown
    end
  end

  defp of_run(_active, _mission, _seen, nil), do: :not_known

  defp of_run(_active, _mission, _seen, %{reading: reading}) do
    case reading do
      working when working in [:moving, :thinking] -> :at_work
      :waiting_on_person -> :waiting
      :stalled -> :stalled
      :paused -> :paused
      _not_known -> :not_known
    end
  end
end
