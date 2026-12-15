defmodule AshEnterpriseWeb.A2ui.PlanningUITest do
  @moduledoc """
  The planning review surface (`PlanningUI`) as the person who reviews it: a candidate's
  detail shows what applying it now would write (the preview counts), and why there is no
  preview once a source has moved. A person without the planning grant opens nothing.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Planning.TestKit
  import AshEnterprise.Test.DailyFixtures, only: [member!: 3]

  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.CheckPipeline
  alias AshEnterpriseWeb.A2ui.PlanningUI

  setup do
    publish_requirements!()
    w = world!()
    a = task!(w, "write", 60)
    task!(w, "review", 30)
    {run, _payload} = solved!(w)
    :ok = CheckPipeline.process(run)
    [candidate] = Planning.list_planning_candidates!(w.aopts)
    %{w: w, candidate: candidate, task: a}
  end

  defp detail(person, candidate) do
    state =
      AshA2ui.Info.context_state_for(PlanningUI, %{"candidate" => candidate.id},
        actor: person.actor,
        tenant: person.tenant
      )

    %{"updateDataModel" => %{"value" => value}} =
      AshA2ui.Info.build_data_model(PlanningUI,
        actor: person.actor,
        tenant: person.tenant,
        context_state: state
      )

    get_in(value, ["detail", "candidate"])
  end

  test "a person without the planning grant opens no candidate", ctx do
    reader = member!(ctx.w.admin, "No planning", [])
    assert detail(reader, ctx.candidate) in [nil, %{}]
  end

  test "a stale candidate says so and counts nothing", ctx do
    Task.set_estimate_mine!(ctx.task.id, 90, ctx.w.aopts)

    shown = detail(ctx.w.admin, ctx.candidate)
    assert shown["preview_status"] == "Stale"
    assert is_nil(shown["preview_schedules"])
    assert is_nil(shown["preview_unschedules"])
  end

  test "a current candidate's detail shows the preview counts", ctx do
    shown = detail(ctx.w.admin, ctx.candidate)
    assert shown["preview_status"] == "Ready"
    assert shown["preview_schedules"] == 2
    assert shown["preview_unschedules"] == 0
  end
end
