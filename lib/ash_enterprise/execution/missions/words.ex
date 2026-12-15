defmodule AshEnterprise.Execution.Missions.Words do
  @moduledoc """
  A mission's reading in words (`AshEnterprise.Execution.Missions.Reading`), in the language of
  the process (`Gettext`). A number is said with what it counts.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Execution.Missions.Reading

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
        count.review > 0 && gettext("%{n} to review", n: count.review),
        count.stale > 0 && gettext("%{n} out of date", n: count.stale),
        count.unknown > 0 && gettext("%{n} not known", n: count.unknown)
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(", ")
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

  @doc "What happened, for one entry of a run's trace (`AshEnterprise.Execution.Entry`)."
  @spec event(map()) :: String.t()
  def event(%{source_ref: "source:" <> _, source: source}),
    do: gettext("Could not read %{source}", source: source)

  def event(%{source: :run} = entry), do: gettext("Run of %{agent}", agent: name(entry))
  def event(%{source: :step, kind: :proposal}), do: gettext("Turn of the model")
  def event(%{source: :step}), do: gettext("Message to the model")

  def event(%{source: :invocation, kind: :logical_operation} = entry),
    do: gettext("Call of %{target}", target: action(entry))

  def event(%{kind: :logical_operation}), do: gettext("Operation")
  def event(%{kind: :attempt}), do: gettext("Attempt")
  def event(%{kind: :observation}), do: gettext("Observation")
  def event(%{kind: :decision}), do: gettext("Decision")
  def event(%{kind: :proposal}), do: gettext("Proposal")
  def event(%{kind: :approval}), do: gettext("Approval")
  def event(%{kind: :effect}), do: gettext("Effect")
  def event(%{kind: :model_call}), do: gettext("Model call")
  def event(%{kind: :process_event}), do: gettext("Process event")

  defp name(%{definition_ref: ref}) when is_binary(ref), do: ref |> String.split("@") |> hd()
  defp name(_not_recorded), do: "?"

  # A governed action is named by its resource and action; the resource's last name will do.
  defp action(entry), do: entry |> name() |> String.split(".") |> Enum.take(-2) |> Enum.join(".")
end
