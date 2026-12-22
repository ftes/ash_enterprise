defmodule AshEnterprise.Planning.DemoDataTest do
  @moduledoc """
  The demo tenant's planning seed (`AshEnterprise.Planning.DemoData`): it does nothing without
  a model directory, then runs through the application's own path, a second fill changes
  nothing, the owner reads a current candidate with its preview, and a person with no grant
  reads none. SYNTHETIC data only; `scripts/planning-demo.sh` walks the demo steps over it.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  # The demo tenant's clinic cites documents in the evidence store.
  @moduletag evidence: true

  require Ash.Query

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.{DemoData, RunWorker}
  alias AshEnterprise.Platform.DemoTenant

  @preview [:preview_status, :preview_schedules, :preview_unschedules]

  setup do
    previous = Application.get_env(:ash_enterprise, :planning_model_dir)
    on_exit(fn -> Application.put_env(:ash_enterprise, :planning_model_dir, previous) end)

    %{organization: organization} = DemoTenant.run!()

    admin =
      User
      |> Ash.Query.filter(email == ^DemoTenant.admin_email())
      |> Ash.read_one!(authorize?: false)

    %{tenant: organization.id, admin: admin}
  end

  defp model_dir! do
    dir = Path.join(System.tmp_dir!(), "planning-demo-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    Application.put_env(:ash_enterprise, :planning_model_dir, dir)
    dir
  end

  defp events(tenant), do: Ash.count!(EventLog, authorize?: false, tenant: tenant)

  test "without a model directory it seeds nothing", %{tenant: tenant, admin: admin} do
    Application.put_env(:ash_enterprise, :planning_model_dir, nil)
    before = events(tenant)

    assert DemoData.populate(tenant, admin) == nil
    assert events(tenant) == before
  end

  test "a person with no grant reads no candidate, and the owner's is current", %{
    tenant: tenant,
    admin: admin
  } do
    model_dir!()
    handles = DemoData.populate(tenant, admin)

    outsider = DemoData.actor!(DemoData.outsider_email(), tenant)
    assert Planning.list_planning_candidates!(actor: outsider, tenant: tenant) == []

    planner = DemoData.actor!(DemoData.planner_email(), tenant)

    assert %{preview_status: :ready, preview_schedules: 2, preview_unschedules: 0} =
             handles.planner_candidate
             |> Planning.get_planning_candidate!(actor: planner, tenant: tenant, load: @preview)
             |> Map.take(@preview)
  end

  test "a second fill returns the same rows and writes nothing", %{tenant: tenant, admin: admin} do
    model_dir!()
    first = DemoData.populate(tenant, admin)
    before = events(tenant)

    assert DemoData.populate(tenant, admin) == first
    assert events(tenant) == before
  end

  # Asking for a run enqueues its solve, and these runs hold a recorded answer: a server that
  # takes their jobs finds them solved and checked.
  test "the jobs of the seeded runs repeat nothing", %{tenant: tenant, admin: admin} do
    model_dir!()
    DemoData.populate(tenant, admin)
    before = events(tenant)

    jobs = all_enqueued(worker: RunWorker)
    assert length(jobs) == Ash.count!(Planning.Run, authorize?: false, tenant: tenant)
    for job <- jobs, do: assert(:ok = perform_job(RunWorker, job.args))
    assert events(tenant) == before
  end
end
