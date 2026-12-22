defmodule AshEnterprise.Execution.Missions.DoneCondition do
  @moduledoc """
  When a run under a mission is done (ADR 0089, section 2): the staged check of
  `AshAgent.Mission.DoneCondition`, with this application's evidence and journeys.

    1. **Observed.** Every criterion with an `"observe"` list is checked by
       `AshAcceptance.AgentRun.Criterion.verdict/2` over the run as evidence
       (`AshEnterprise.Execution.Missions.AgentRuns`): its steps, its invocations and what
       the audit log says it wrote, read as completed with its final answer.
    2. **Journeys.** Every criterion that names a journey is met when the journey's
       approved run proves it now (`AshEnterprise.Execution.Missions.Journeys`). The stage
       runs only when the observed criteria found nothing `not_met`.
    3. **Judged.** Every other criterion is judged over the run's evidence by
       `AshEnterprise.Execution.Missions.Judge`: the `ash_acceptance` judge, with
       `AshJudgments.Acceptance` deciding over an `ash_judgments` profile. With no
       certified band table its answer is `review`, so a person decides
       (`AshAgent.Run`'s `decide`); with no judge configured, or one that is down, the
       criterion is `insufficient` and a person decides too. The judge behaviours stay in
       `ash_acceptance` (ADR 0089, section 3).

  A stage that cannot run makes the criteria it covers `insufficient`, never a pass.
  There is no self-check turn.
  """

  use AshAgent.Mission.DoneCondition

  alias AshAgent.Mission.DoneCondition, as: Staged
  alias AshEnterprise.Execution.Missions.{AgentRuns, Journeys, Judge}

  # Journey criteria are the journeys stage's: the staged check sees the others, and its
  # journeys stage is given these (a criterion with no `"observe"` would otherwise reach
  # the judged stage).
  @impl true
  def check(run, mission, output, opts) do
    criteria = Enum.map(mission.criteria || [], &stringify/1)
    {journeys, others} = Enum.split_with(criteria, &Journeys.journey?/1)

    Staged.staged(
      __MODULE__,
      run,
      %{mission | criteria: others},
      output,
      Keyword.put(opts, :journey_criteria, journeys)
    )
  end

  @impl true
  def evidence(run, _mission, output, opts),
    do: AgentRuns.evidence(run, tenant: opts[:tenant], output: output)

  @impl true
  def judge(criterion, _run, _mission, opts), do: Judge.verdict(criterion, opts)

  @impl true
  def journeys(_run, _mission, _observed, opts) do
    {:ok,
     for criterion <- opts[:journey_criteria] || [] do
       result = Journeys.verdict(criterion)

       %{
         "id" => criterion["id"],
         "version" => criterion["version"],
         "verdict" => result["verdict"],
         "reasons" => result["reasons"]
       }
     end}
  end

  defp stringify(%{} = map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
