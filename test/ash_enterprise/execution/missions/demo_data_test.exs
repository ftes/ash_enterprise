defmodule AshEnterprise.Execution.Missions.DemoDataTest do
  @moduledoc """
  The demo tenant's missions (`AshEnterprise.Execution.Missions.DemoData`): one for each place
  a mission can be found in, and the same ones however often the demo runs. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  # The demo's clinic ingests its licence documents into the evidence store.
  @moduletag evidence: true

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions.Board
  alias AshEnterprise.Platform.DemoTenant
  alias AshEnterprise.Security.ActorContext

  test "each stands where it should, and a second run adds none" do
    %{organization: organization, clinic: clinic, missions: [_ | _]} = DemoTenant.run!()
    context = ActorContext.build(clinic.director, tenant: organization.id)
    opts = [actor: ActorContext.attach(clinic.director, context), tenant: organization.id]

    {:ok, boards, false} = Board.list(opts)

    assert Map.new(boards, &{&1.mission.goal_item, {&1.standing, counted(&1)}}) == %{
             "Read a licence without changing anything" => {:met, [:met, :met, :met]},
             "Record what a licence says" => {:not_met, [:met, :not_met, :unknown]},
             "Sum up a licence for the coordinator" => {:waiting, [:met, :unknown]},
             "Sum up a licence for the committee" => {:accepted, [:met, :unknown]},
             "Check a licence in a single look" => {:waiting, [:unknown, :unknown]},
             "Read the licences due next quarter" => {:not_started, [:unknown, :unknown]},
             "Compare two register extracts" => {:needs_approval, [:unknown, :unknown]}
           }

    runs = Execution.list_agent_runs!(opts) |> MapSet.new(& &1.id)
    assert %{missions: []} = DemoTenant.run!()
    {:ok, again, false} = Board.list(opts)
    assert length(again) == length(boards)
    assert Execution.list_agent_runs!(opts) |> MapSet.new(& &1.id) == runs
  end

  defp counted(board), do: Enum.map(board.criteria, & &1.state)
end
