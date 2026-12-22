defmodule AshEnterprise.Execution.Missions do
  @moduledoc """
  What this application supplies to missions (ADR 0089), beside the resource
  (`AshEnterprise.Execution.Mission`):

    * `AshEnterprise.Execution.Missions.AgentRuns`: its agent runs as `ash_acceptance`
      evidence (`AshAcceptance.AgentRun.Source`), read from a run's steps, invocations and
      audit rows;
    * `AshEnterprise.Execution.Missions.DoneCondition`: when a run under a mission is
      done, in three stages (observed, journeys, judged);
    * `AshEnterprise.Execution.Missions.Journeys`: the journeys stage, over the approved
      runs `ash_journeys` locks.

  A criterion is data with string keys, as `AshAcceptance.AgentRun.Criterion` reads it.
  `criteria_lock/1` is the digest a mission binds over its criteria: the SHA-256 of the
  canonical JSON (RFC 8785, `AshAgent.Digest`) of each criterion's id, version and hash, so
  any change to a criterion's text or observations changes the lock, and the approval
  over it stops holding (`AshAgent.Mission.Approval`).

  `check/1` reads a verdict onto ADR 0079's check: `met` and `attested` are `passed`,
  `not_met` is `failed`, and `insufficient`, `review`, `unreachable` or anything else is
  `incomplete`. Unknown never passes.
  """

  alias AshAcceptance.AgentRun.Criterion

  @doc "The lock of `criteria` (see the moduledoc)."
  @spec criteria_lock([map()]) :: String.t()
  def criteria_lock(criteria) do
    criteria
    |> Enum.map(fn criterion ->
      c = Criterion.normalize(criterion)
      %{"id" => c["id"], "version" => c["version"], "hash" => Criterion.hash(c)}
    end)
    |> Enum.sort_by(& &1["id"])
    |> AshAgent.Digest.sha256_hex()
  end

  @doc "ADR 0079's check of `verdict` (see the moduledoc)."
  @spec check(term()) :: :passed | :failed | :incomplete
  def check(verdict) do
    case AshAgent.Mission.Verdict.normal(verdict) do
      "met" -> :passed
      "not_met" -> :failed
      _unknown -> :incomplete
    end
  end
end
