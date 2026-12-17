defmodule AshEnterpriseWeb.E2E.OperatedRunTest do
  @moduledoc """
  The offboarding journey walked as an operated run (`AshBrowserTests.Journeys.Operated`)
  against this application's test endpoint, treated as a remote deployment: the runner
  reaches it only by its base URL, signs each persona in through the real sign-in form with
  the credentials `mix ash_enterprise.journeys.operated.prepare` wrote, and begins and
  finishes the run over the API with the administrator persona's key. The deployment proves
  the run from its own audit rows and process tasks, dates it by its own clock, and records
  it as evidence of the class `EvidenceSink.environment_class/2` gives.

  Outside `test/e2e/journeys`, so the run is never a candidate for approval; its runs and
  lock live in a directory of its own. Not async: the browser's requests, and the runner's
  own calls to the API, carry no sandbox metadata, as a remote deployment's would not, so
  the test adopts them (`AshBrowserTests.SandboxHook.adopt/1`): every request without
  metadata is allowed on this test's owner, and nothing else is. Not shared mode, which
  also hands the connection to the stragglers of earlier tests, one of which, killed while
  holding it, took the owner down mid-run (issue #242). And the credentials file is named
  by an environment variable, which is the whole VM's.
  """

  use ExUnit.Case, async: false
  use Playwright.Test, trace: :off, screenshot: :off

  alias AshBrowserTests.Journeys.Operated
  alias AshBrowserTests.SandboxHook
  alias AshCompliance.Domain
  alias AshEnterprise.Journeys.{EvidenceSink, Offboarding, OperatedRun, OperatedTenant, World}
  alias AshJourneys.{Lock, Manifest}

  @moduletag :e2e
  @moduletag timeout: 300_000

  @id "revoke_a_leavers_access"
  @env "JOURNEYS_CREDENTIALS_FILE"

  setup do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(AshEnterprise.Repo)
    SandboxHook.adopt(Phoenix.Ecto.SQL.Sandbox.metadata_for([AshEnterprise.Repo], owner))

    on_exit(fn ->
      SandboxHook.release()
      Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    root = Path.join(System.tmp_dir!(), "operated-run-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)

    # The runner's own directory: the lock it reads its pinned browser from (this
    # application's), and where it claims its run.
    {:ok, lock} = Lock.read(Application.app_dir(:ash_enterprise))
    Lock.write!(lock, root)

    previous_env = System.get_env(@env)

    previous =
      for key <- [:deployment_commit, :deployment_class],
          do: {key, Application.get_env(:ash_enterprise, key)}

    on_exit(fn ->
      if previous_env, do: System.put_env(@env, previous_env), else: System.delete_env(@env)

      for {key, value} <- previous do
        if value,
          do: Application.put_env(:ash_enterprise, key, value),
          else: Application.delete_env(:ash_enterprise, key)
      end

      File.rm_rf!(root)
    end)

    # The deployment runs the commit the runner is at, as a deployment of this checkout.
    Application.put_env(:ash_enterprise, :deployment_commit, runner_commit())

    credentials = Path.join(root, "credentials.json")
    %{organization: organization} = OperatedTenant.prepare!(credentials)
    System.put_env(@env, credentials)

    # Publishing the pack is the tenant administrator's act on a deployment we operate.
    {:ok, bound} = OperatedTenant.bound(OperatedTenant.journeys()[@id].ir, organization.id)
    :ok = World.publish_drafts!("offboarding", bound["admin"], organization.id)

    %{root: root, tenant: organization.id}
  end

  # What the runner records as the manifest's commit (`AshBrowserTests.Journeys`).
  defp runner_commit do
    System.get_env("GITHUB_SHA") ||
      case System.cmd("git", ["rev-parse", "HEAD"], stderr_to_stdout: true) do
        {sha, 0} -> String.trim(sha)
        _not_a_checkout -> "unknown"
      end
  end

  test "an operated run of offboarding is proven, dated and recorded by the deployment", ctx do
    result =
      Operated.run(AshEnterpriseWeb.E2E.JourneyHost, @id, "en",
        base_url: AshEnterpriseWeb.Endpoint.url(),
        root: ctx.root,
        journeys: [Offboarding]
      )

    assert result.status == :passed, inspect(Map.take(result, [:status, :reason, :note]))
    assert [run] = Ash.read!(OperatedRun, tenant: ctx.tenant, authorize?: false)
    assert run.outcome == :passed, inspect(run.reasons)
    assert result.note =~ ": passed"
    assert run.reasons == []
    assert DateTime.compare(run.finished_at, run.begun_at) == :gt
    assert %{"deactivate" => correlation} = run.proof

    class =
      EvidenceSink.environment_class(
        :operated,
        Application.get_env(:ash_enterprise, :deployment_class)
      )

    for control <- ["CC6.2", "CC6.3"] do
      assert [artifact] = Domain.evidence_for_control!(ctx.tenant, control, authorize?: false)
      assert artifact.environment_class == class
      assert DateTime.compare(artifact.collected_at, run.finished_at) == :eq

      assert {:ok, %Manifest{} = recorded} = Manifest.decode(artifact.content)
      assert recorded.environment == :operated
      assert recorded.started_at == run.begun_at
      assert recorded.finished_at == run.finished_at
      assert Enum.find(recorded.steps, &(&1.name == "deactivate")).correlation_id == correlation
    end
  end
end
