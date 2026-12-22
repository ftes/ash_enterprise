defmodule AshEnterprise.Execution.Missions.Words do
  @moduledoc """
  A mission's reading in words (`AshEnterprise.Execution.Missions.Reading`), in the language of
  the process (`Gettext`). A number is said with what it counts.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Execution.Missions.Reading

  @doc """
  What a person wrote for a mission, a goal or a criterion's wording, in the language of the
  process where the `missions` domain translates it, and as written where it does not. Only
  what is shown is translated: the mission keeps the text it was approved over, so its
  `criteria_lock` and approval digest do not depend on the reader's language.
  """
  @spec said(String.t() | nil) :: String.t() | nil
  def said(text) when is_binary(text) and text != "",
    do: Gettext.dgettext(AshEnterpriseWeb.Gettext, "missions", text)

  def said(text), do: text

  @doc "Where a mission stands."
  @spec standing(atom()) :: String.t()
  def standing(:needs_approval), do: gettext("Not approved yet")
  def standing(:approval_lapsed), do: gettext("Changed since it was approved")
  def standing(:not_started), do: gettext("Not started")
  def standing(:at_work), do: gettext("At work")
  def standing(:waiting), do: gettext("Waiting for a person")
  def standing(:paused), do: gettext("Paused")
  def standing(:stalled), do: gettext("Stalled")
  def standing(:met), do: gettext("Done: every criterion met")
  def standing(:accepted), do: gettext("Result accepted by a person")
  def standing(:not_met), do: gettext("Ended: a criterion was not met")
  def standing(:ended_unknown), do: gettext("Ended: not every criterion is known")
  def standing(:failed), do: gettext("Ended: the run failed")
  def standing(:cancelled), do: gettext("Cancelled")
  def standing(:hidden), do: gettext("Its run is hidden from you")
  def standing(:not_known), do: gettext("How it is doing is not known")
  def standing(:retired), do: gettext("Retired")

  @doc """
  What the mission waits for from a person, or nil. `reading` is its run's while it has not
  ended.
  """
  @spec waits_for(atom(), AshAgent.Run.Reading.t() | nil) :: String.t() | nil
  def waits_for(:needs_approval, _reading), do: gettext("A person's approval")
  def waits_for(:approval_lapsed, _reading), do: gettext("A person's approval of the change")

  def waits_for(:waiting, %{reasons: [reason | _]}), do: reason(reason)
  def waits_for(:waiting, _no_reason), do: gettext("A person")
  def waits_for(_standing, _reading), do: nil

  defp reason(%{code: :needs_decision, waits_on: :review}), do: gettext("A review of its result")

  defp reason(%{code: :needs_decision, waits_on: :budget}),
    do: gettext("A decision: its token budget is spent")

  defp reason(%{code: :needs_decision, waits_on: :limit}),
    do: gettext("A decision: it has reached a limit")

  defp reason(%{code: :needs_approval}), do: gettext("Approval of a call it asked for")
  defp reason(%{code: :needs_answer}), do: gettext("An answer to a question it asked")

  defp reason(%{code: :needs_resolution}),
    do: gettext("A person to settle what came of a call")

  defp reason(%{code: :child_waits}), do: gettext("A person: a run it started waits")
  defp reason(_other), do: gettext("A person")

  @doc "How many of the mission's criteria are met, not met and so on."
  @spec count([Reading.row()]) :: String.t()
  def count(rows) do
    count = Reading.count(rows)

    if count.of == 0 do
      gettext("No criteria")
    else
      [
        ngettext("%{met} of 1 criterion met", "%{met} of %{count} criteria met", count.of,
          met: count.met
        ),
        count.not_met > 0 && gettext("%{n} not met", n: count.not_met),
        count.waived > 0 && gettext("%{n} waived", n: count.waived),
        count.review > 0 && gettext("%{n} to review", n: count.review),
        count.stale > 0 && gettext("%{n} out of date", n: count.stale),
        count.unknown > 0 && gettext("%{n} not known", n: count.unknown)
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(", ")
    end
  end

  @doc """
  What a person's review of a criterion says, or nil where there is none: who accepted or
  waived it, and why, or that it is out of date and no longer counts. `who` names the person.
  """
  @spec reviewed(map() | nil, boolean(), String.t()) :: String.t() | nil
  def reviewed(nil, _holds?, _who), do: nil

  def reviewed(review, true, who) do
    case {review.decision, review.reason} do
      {:accept, reason} when reason in [nil, ""] ->
        gettext("Accepted by %{who}.", who: who)

      {:accept, reason} ->
        gettext("Accepted by %{who}: %{reason}", who: who, reason: reason)

      {:waive, reason} ->
        gettext("Waived by %{who}: %{reason}", who: who, reason: reason)
    end
  end

  def reviewed(review, false, who) do
    case review.decision do
      :accept ->
        gettext("Out of date: accepted by %{who} before the criteria or the run changed.",
          who: who
        )

      :waive ->
        gettext("Out of date: waived by %{who} before the criteria or the run changed.",
          who: who
        )
    end
  end

  @doc "Why a criterion is neither met nor not met, or nil."
  @spec why(atom(), atom() | nil) :: String.t() | nil
  def why(:review, _why), do: gettext("The check proposes a verdict. A person decides.")
  def why(_state, :no_run), do: gettext("No run has been started.")
  def why(_state, :no_verdict), do: gettext("The run ended without a verdict.")
  def why(_state, :unread), do: gettext("The verdict could not be read.")
  def why(_state, :not_checked_yet), do: gettext("The run has not got to the check yet.")

  def why(_state, :not_reached),
    do: gettext("Not measured: the check stopped at a criterion that was not met.")

  def why(_state, :not_measured), do: gettext("Not measured: the verdict does not name it.")
  def why(_state, :not_settled), do: gettext("The check did not settle it.")
  def why(_state, :two_verdicts), do: gettext("The run recorded more than one verdict on it.")
  def why(_state, :run_hidden), do: gettext("The run it is judged on is hidden from you.")
  def why(_state, :evidence_hidden), do: gettext("Part of its evidence is hidden from you.")

  def why(_state, :criteria_changed),
    do: gettext("The criteria have changed since it was checked.")

  def why(_state, :went_on), do: gettext("The run went on after this check.")
  def why(_state, nil), do: nil

  @doc "How a criterion is checked."
  @spec check(atom()) :: String.t()
  def check(:observed), do: gettext("By rule, on what the run did")
  def check(:journey), do: gettext("By the approved run of a journey")
  def check(:judged), do: gettext("By judgment, of what the run did")

  @doc """
  What the check found of a criterion (`AshEnterprise.Execution.Missions.Reading`), in words:
  why it is not known where it is not, else what its observations came to. `call` names an
  action an agent asks for by its tool's name (`AshEnterprise.Surfaces.ActionName`).
  """
  @spec found(Reading.row(), (String.t() -> String.t() | nil)) :: String.t() | nil
  def found(%{why: why} = row, _call) when not is_nil(why), do: why(row.state, why)
  def found(%{state: :retired}, _call), do: gettext("It no longer counts.")

  def found(%{state: state, check: :observed, observe: [_ | _] = observe}, call)
      when state in [:met, :not_met, :review] do
    observed = Enum.map(observe, &holds(&1, call))

    case {state, observed} do
      {:not_met, [one]} ->
        broken(one)

      {:not_met, several} ->
        gettext("Not all of these held: %{what}", what: Enum.map_join(several, " ", &held/1))

      {:review, _observed} ->
        why(:review, nil)

      {:met, all} ->
        Enum.map_join(all, " ", &held/1)
    end
  end

  def found(%{state: :met, check: :journey}, _call),
    do: gettext("The approved run of its journey passed.")

  def found(%{state: :not_met, check: :journey}, _call),
    do: gettext("The approved run of its journey did not pass.")

  def found(%{state: :met}, _call), do: gettext("A judge found that it holds.")
  def found(%{state: :not_met}, _call), do: gettext("A judge found that it does not hold.")
  def found(%{state: :review}, _call), do: why(:review, nil)
  def found(_row, _call), do: nil

  # What an observation says, as `{:holds, its words when it holds, its words when it does not}`.
  defp holds(%{"type" => "tool_called", "any_of" => [_ | _] = names}, call) do
    calls = Enum.map_join(names, ", ", &quoted(&1, call))

    {:holds, gettext("It asked for one of %{calls}.", calls: calls),
     gettext("It asked for none of %{calls}.", calls: calls)}
  end

  defp holds(%{"type" => "tool_called", "target" => name}, call) do
    {:holds, gettext("It asked for %{call}.", call: quoted(name, call)),
     gettext("It never asked for %{call}.", call: quoted(name, call))}
  end

  defp holds(%{"type" => "tool_not_called", "target" => name}, call) do
    {:holds, gettext("It never asked for %{call}.", call: quoted(name, call)),
     gettext("It asked for %{call}.", call: quoted(name, call))}
  end

  defp holds(%{"type" => "args_match", "target" => name}, call) do
    {:holds, gettext("It asked for %{call} with the expected input.", call: quoted(name, call)),
     gettext("It did not ask for %{call} with the expected input.", call: quoted(name, call))}
  end

  defp holds(%{"type" => "approval_requested", "target" => name}, call) do
    {:holds, gettext("It asked a person to approve %{call}.", call: quoted(name, call)),
     gettext("It did not ask a person to approve %{call}.", call: quoted(name, call))}
  end

  defp holds(%{"type" => "prohibited_effect"}, _call) do
    {:holds, gettext("It caused no effect it may not cause."),
     gettext("It caused an effect it may not cause.")}
  end

  defp holds(%{"type" => "max_steps", "limit" => limit}, _call) when is_integer(limit) do
    {:holds, ngettext("It took at most 1 step.", "It took at most %{count} steps.", limit),
     ngettext("It took more than 1 step.", "It took more than %{count} steps.", limit)}
  end

  defp holds(%{"type" => "output_matches"}, _call) do
    {:holds, gettext("Its answer is the one expected."),
     gettext("Its answer is not the one expected.")}
  end

  defp holds(%{"type" => "facts"}, _call) do
    {:holds, gettext("Its answer holds the expected facts."),
     gettext("Its answer lacks an expected fact.")}
  end

  defp holds(%{"type" => "cites"}, _call) do
    {:holds, gettext("It cites the expected sources."),
     gettext("It does not cite every expected source.")}
  end

  defp holds(%{"type" => "proposal"}, _call) do
    {:holds, gettext("It made the expected proposal."), gettext("It made no such proposal.")}
  end

  defp holds(_other, _call) do
    {:holds, gettext("What it observes holds."), gettext("What it observes does not hold.")}
  end

  defp held({:holds, held, _broken}), do: held
  defp broken({:holds, _held, broken}), do: broken

  defp quoted(name, call) do
    case call.(name) do
      nil -> gettext("a call this application does not know")
      label -> gettext("“%{call}”", call: label)
    end
  end

  @doc "Why a run ended without success, from its error code, or nil."
  @spec ended(String.t() | nil) :: String.t() | nil
  def ended(nil), do: nil
  def ended("criteria_not_met"), do: gettext("a criterion was not met")
  def ended("verdict_rejected"), do: gettext("a person rejected its result")
  def ended("not_permitted"), do: gettext("it asked for a call it may not make")
  def ended("deadline_passed"), do: gettext("its time ran out")
  def ended("approval_rejected"), do: gettext("a person refused a call it asked for")
  def ended("token_budget"), do: gettext("its token budget was spent")
  def ended("not_found_on_reconcile"), do: gettext("what came of a call could not be found")
  def ended("no_fixture"), do: gettext("a recorded answer it needed was missing")
  def ended("definition_drift"), do: gettext("its definition changed while it ran")
  def ended("output_uncastable"), do: gettext("its answer was not in the form asked for")
  def ended("no_authority"), do: gettext("it had no authority to act")
  def ended("invalid_request"), do: gettext("it asked for something that is not valid")
  def ended("empty_turn"), do: gettext("the model gave no answer")
  def ended("delegation_over"), do: gettext("a run it started went past its limits")
  def ended("cancel_requested"), do: gettext("a person cancelled it")
  def ended("attempts_exhausted"), do: gettext("a call failed at every attempt")
  def ended("approved_by_requester"), do: gettext("the person who asked approved it")
  def ended(_other), do: gettext("for a reason this page cannot name")

  @doc "The run itself, by its agent, and why it ended where it did not succeed."
  @spec run(String.t(), String.t() | nil) :: String.t()
  def run(agent, nil), do: gettext("Run of %{agent}", agent: agent)

  def run(agent, why),
    do: gettext("Run of %{agent}, ended: %{why}", agent: agent, why: why)

  @doc "A turn of the model: what it answered, or the calls it asked for, by their names."
  @spec turn([String.t()]) :: String.t()
  def turn([]), do: gettext("The model answered.")

  def turn(calls) do
    asked =
      calls
      |> Enum.frequencies()
      |> Enum.sort_by(fn {label, _times} -> Enum.find_index(calls, &(&1 == label)) end)
      |> Enum.map_join(", ", fn
        {label, 1} -> gettext("“%{call}”", call: label)
        {label, times} -> gettext("“%{call}” (%{times} times)", call: label, times: times)
      end)

    ngettext(
      "The model asked for a call: %{calls}",
      "The model asked for %{count} calls: %{calls}",
      length(calls),
      calls: asked
    )
  end

  @doc "A call the run made, by its name, with how many attempts it took and what came of it."
  @spec call(String.t(), non_neg_integer(), boolean()) :: String.t()
  def call(label, attempts, effect?) do
    tried =
      case attempts do
        0 -> nil
        n -> ngettext("1 attempt", "%{count} attempts", n)
      end

    [label, tried, effect? && gettext("done")]
    |> Enum.filter(&is_binary/1)
    |> case do
      [only] -> only
      [label | more] -> gettext("%{call} (%{what})", call: label, what: Enum.join(more, ", "))
    end
  end

  @doc "Results of the run's calls given to the model."
  @spec results(pos_integer()) :: String.t()
  def results(count),
    do:
      ngettext(
        "The model was given what a call returned.",
        "The model was given what %{count} calls returned.",
        count
      )

  @doc "A message the run itself added for the model."
  @spec message() :: String.t()
  def message, do: gettext("The run added a message for the model.")

  @doc "Anything else a run's trace holds, by what it is."
  @spec other(atom()) :: String.t()
  def other(:decision), do: gettext("A rule decided.")
  def other(:approval), do: gettext("A person approved.")
  def other(:observation), do: gettext("Something was observed.")
  def other(:proposal), do: gettext("Something was proposed.")
  def other(:effect), do: gettext("Something took effect.")
  def other(:process_event), do: gettext("A process moved on.")
  def other(_kind), do: gettext("A step of the work.")

  @doc "A part of the trace that could not be read."
  @spec unread() :: String.t()
  def unread, do: gettext("Part of what happened could not be read.")
end
