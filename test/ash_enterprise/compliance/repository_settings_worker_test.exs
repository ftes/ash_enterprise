defmodule AshEnterprise.Compliance.RepositorySettingsWorkerTest do
  @moduledoc """
  The scheduled CC8.1 sweep: the forge's own review-before-merge settings recorded
  through `AshCompliance.Evidence.Runner` (`method: :test`, `environment_class:
  :production`), a protection that does not require review filed as a finding at the
  scope's grain, a declared compensating control reading `:compensated` on a
  one-maintainer repository, and a passing sweep resolving the findings an earlier one
  opened.

  The forge is served from the recorded fixtures through `Req.Test` at the transport
  boundary (`AshOperationsGithub.Transport`); no forge is called. Runs `async: false`:
  the transport's configuration is application environment, and the environment is
  per-node.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  alias AshCompliance.Evidence.Producers.GithubBranchProtection
  alias AshCompliance.Ownership.Evidence
  alias AshEnterprise.Compliance.RepositorySettingsWorker
  alias AshOperationsGithub.Transport

  @fixtures "test/fixtures/ash_operations_github/github"
  @now ~U[2026-12-03 06:00:00Z]

  setup do
    Application.put_env(:ash_operations_github, Transport,
      api: "https://api.github.test",
      token: "test-token",
      sleep: fn _ -> :ok end,
      base_backoff_ms: 0,
      req_options: [plug: {Req.Test, __MODULE__}, retry: false]
    )

    Req.Test.stub(__MODULE__, &github/1)

    on_exit(fn -> Application.delete_env(:ash_operations_github, Transport) end)

    %{org: Ash.UUID.generate()}
  end

  defp github(conn) do
    routes = %{
      "/repos/example-agency/site" => {200, "repo_site"},
      "/repos/example-agency/site/rules/branches/main" => {200, "rules_site"},
      "/repos/example-agency/site/rulesets/101" => {200, "ruleset_site"},
      "/repos/example-agency/site/branches/main/protection" => {404, "protection_404"},
      "/repos/example-agency/handbook" => {200, "repo_handbook"},
      "/repos/example-agency/handbook/rules/branches/trunk" => {200, "rules_handbook"},
      "/repos/example-agency/handbook/branches/trunk/protection" => {200, "protection_handbook"}
    }

    {status, fixture} = Map.get(routes, conn.request_path, {403, "protection_404"})

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, File.read!("#{@fixtures}/#{fixture}.json"))
  end

  defp run(org, extra \\ []) do
    RepositorySettingsWorker.run(
      Keyword.merge(
        [
          organization: org,
          repositories: ["example-agency/site", "example-agency/handbook"],
          now: @now
        ],
        extra
      )
    )
  end

  defp artifacts(org) do
    {:ok, artifacts} = Evidence.for_control(org, "CC8.1", authorize?: false)
    Enum.filter(artifacts, &(&1.collector == GithubBranchProtection.producer()))
  end

  defp finding(org, scope) do
    org
    |> AshCompliance.Domain.findings_for_organization!(authorize?: false)
    |> Enum.find(
      &(&1.control_id == "CC8.1" and &1.subject_type == "evidence_scope" and
          &1.subject_id == scope)
    )
  end

  test "a disabled worker does nothing" do
    Application.put_env(:ash_enterprise, RepositorySettingsWorker, enabled: false)
    on_exit(fn -> Application.delete_env(:ash_enterprise, RepositorySettingsWorker) end)

    assert {:ok, :disabled} = RepositorySettingsWorker.perform(%Oban.Job{})
  end

  test "records evidence through the runner per scope, findings for the checks that fail",
       %{org: org} do
    assert {:ok, results} = run(org)

    assert Enum.sort(results) == [
             {"github:example-agency/handbook", 4},
             {"github:example-agency/site", :ok}
           ]

    artifacts = artifacts(org)

    # One artifact per criterion and scope, recorded as production through the runner.
    assert length(artifacts) == 2

    assert Enum.all?(
             artifacts,
             &(&1.control_id == "CC8.1" and &1.method == :test and
                 &1.environment_class == :production and
                 &1.subject_type == "evidence_scope")
           )

    # The handbook requires no reviews and no checks, and allows force pushes: a finding
    # naming the producer, at the scope's grain.
    assert %{status: :noncompliant, gap: "evidence_producer_check_failed"} =
             finding(org, "github:example-agency/handbook")

    assert finding(org, "github:example-agency/handbook").explanation ==
             "4 check(s) failed in github:example-agency/handbook: review_required, " <>
               "status_checks_required, force_push_blocked, deletion_blocked"

    # The site passes everything, so no finding and nothing to resolve.
    assert finding(org, "github:example-agency/site") == nil
  end

  test "a scope the forge refuses records unknown evidence and the sweep still records",
       %{org: org} do
    Req.Test.stub(__MODULE__, fn conn ->
      if conn.request_path == "/repos/example-agency/private" do
        conn |> Plug.Conn.send_resp(403, ~s({"message": "Forbidden"}))
      else
        github(conn)
      end
    end)

    assert {:ok, results} =
             run(org, repositories: ["example-agency/private", "example-agency/site"])

    # The unreadable scope reports only an `:unknown` check, which the runner drops: no
    # entry, no artifact, no finding — a provider error is a gap in the evidence (the
    # criterion reads unknown through staleness), not a verdict.
    assert Enum.sort(results) == [{"github:example-agency/site", :ok}]

    refute Enum.any?(artifacts(org), &(&1.subject_id == "github:example-agency/private"))
    assert finding(org, "github:example-agency/private") == nil

    # The healthy repository still records.
    assert Enum.any?(artifacts(org), &(&1.subject_id == "github:example-agency/site"))
  end

  test "a declared compensating control reads compensated on a one-maintainer repository",
       %{org: org} do
    compensation = %{
      reason: "One maintainer: CI gates every change before merge.",
      controls: ["status_checks_required", "force_push_blocked"],
      review_by: ~D[2027-03-01]
    }

    assert {:ok, results} =
             run(org, min_approvals: 0, compensating_control: compensation)

    # The site's compensation holds (status checks and no force pushes are enforced), so
    # its criterion reads compensated; the handbook's controls are not enforced.
    assert Enum.sort(results) == [
             {"github:example-agency/handbook", 4},
             {"github:example-agency/site", :compensated}
           ]

    assert finding(org, "github:example-agency/site") == nil
    assert %{status: :noncompliant} = finding(org, "github:example-agency/handbook")
  end

  test "a passing sweep resolves the findings an earlier one opened", %{org: org} do
    assert {:ok, _} = run(org)
    assert %{resolved_at: nil} = finding(org, "github:example-agency/handbook")

    # The handbook tightens up: the next sweep resolves the finding.
    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/repos/example-agency/handbook/rules/branches/trunk" ->
          send_json(conn, 200, "rules_site_empty")

        "/repos/example-agency/handbook/branches/trunk/protection" ->
          send_json(conn, 200, "protection_site_admins_enforced")

        _ ->
          github(conn)
      end
    end)

    assert {:ok, _} = run(org, now: ~U[2026-12-04 06:00:00Z])

    assert %{resolved_at: %DateTime{}} = finding(org, "github:example-agency/handbook")
  end

  defp send_json(conn, status, fixture) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, File.read!("#{@fixtures}/#{fixture}.json"))
  end
end
