defmodule AshEnterprise.Acceptance.CertifyWorkflowTest do
  @moduledoc """
  The certify workflow's shape (`.github/workflows/certify-homelab.yml`, JRN-93), read as
  YAML, for what cannot be run in a test:

    * only a manual dispatch starts it, with the commit as input; no pull request event
      (or any other) can, so a fork's pull request never reaches its environment;
    * the jobs are guarded to a dispatch of main in this repository, and the one that
      holds secrets runs in the `homelab-certify` environment and needs the gate job,
      which refuses a commit with any required check red or pending;
    * no secret is read outside that environment's job, and no address or host name is
      written in the file;
    * the judge's reachability is checked before the compile, as a hard stop;
    * the last step leaves the tailnet with `if: always()`, so it runs when the compile
      failed too.
  """

  use ExUnit.Case, async: true

  @path Path.expand("../../../.github/workflows/certify-homelab.yml", __DIR__)

  setup_all do
    text = File.read!(@path)
    %{text: text, yaml: YamlElixir.read_from_string!(text)}
  end

  # YAML 1.1 readers take a bare `on` key as `true`.
  defp triggers(yaml), do: yaml["on"] || yaml[true]

  test "only workflow_dispatch starts it, with the commit as a required input", %{yaml: yaml} do
    assert Map.keys(triggers(yaml)) == ["workflow_dispatch"]

    assert %{"commit" => %{"required" => true, "type" => "string"}} =
             triggers(yaml)["workflow_dispatch"]["inputs"]
  end

  test "no pull request, push, schedule or workflow_run event appears anywhere", %{text: text} do
    for event <- ~w(pull_request pull_request_target push: schedule workflow_run workflow_call) do
      refute text =~ ~r/^\s*#{event}/m, "#{event} must not trigger the certify workflow"
    end
  end

  test "the gate job runs only for a dispatch of main in this repository", %{yaml: yaml} do
    guard = yaml["jobs"]["gate"]["if"]

    for part <- [
          "github.repository == 'lukegalea/ash_enterprise'",
          "github.event_name == 'workflow_dispatch'",
          "github.ref == 'refs/heads/main'"
        ],
        do: assert(guard =~ part)
  end

  test "the gate job refuses the commit with the checks task and holds no secret", %{yaml: yaml} do
    gate = yaml["jobs"]["gate"]
    runs = Enum.map_join(gate["steps"], "\n", &(&1["run"] || ""))
    assert runs =~ "mix ash_enterprise.certify.checks --commit"
    assert gate["permissions"] == %{"contents" => "read", "checks" => "read", "actions" => "read"}
    refute inspect(gate) =~ "secrets."
    refute Map.has_key?(gate, "environment")
  end

  test "the certify job needs the gate, runs in the homelab-certify environment, and is the only one with id-token",
       %{yaml: yaml} do
    certify = yaml["jobs"]["certify"]
    assert certify["needs"] == "gate"
    assert certify["environment"] == "homelab-certify"
    assert certify["permissions"]["id-token"] == "write"
    assert yaml["permissions"] == %{"contents" => "read"}

    for {name, job} <- yaml["jobs"], name != "certify" do
      refute get_in(job, ["permissions", "id-token"]), "#{name} must not mint an OIDC token"
      refute inspect(job) =~ "secrets.", "#{name} must not read a secret"
    end
  end

  test "the certify job checks out the commit, and refuses evidence of another commit", %{
    yaml: yaml
  } do
    steps = yaml["jobs"]["certify"]["steps"]
    assert %{"with" => %{"ref" => "${{ inputs.commit }}"}} = hd(steps)
    download = Enum.find(steps, &((&1["name"] || "") =~ "Download"))
    assert download["run"] =~ ~s([ "$head" = "$COMMIT" ])
    assert download["run"] =~ "journey-runs"
  end

  test "the judge is checked before the compile, and its absence stops the job", %{yaml: yaml} do
    names = Enum.map(yaml["jobs"]["certify"]["steps"], &(&1["name"] || &1["uses"] || ""))
    reach = Enum.find_index(names, &(&1 =~ "judge answers"))
    compile = Enum.find_index(names, &(&1 =~ "Compile the criteria"))
    assert reach < compile

    step = Enum.at(yaml["jobs"]["certify"]["steps"], reach)
    assert step["run"] =~ "JUDGE_UNAVAILABLE"
    assert step["run"] =~ "exit 10"
    refute Map.has_key?(step, "continue-on-error")
  end

  test "no step of the certify job continues on error", %{yaml: yaml} do
    for step <- yaml["jobs"]["certify"]["steps"] do
      refute step["continue-on-error"], "#{inspect(step["name"])} must stop the job"
    end
  end

  test "the last step leaves the tailnet whatever happened before it", %{yaml: yaml} do
    last = List.last(yaml["jobs"]["certify"]["steps"])
    assert last["if"] == "always()"
    assert last["run"] =~ "tailscale logout"
    assert last["run"] =~ "still on the tailnet"
  end

  test "the tailnet node is tagged, named per run, and joined by federated identity",
       %{yaml: yaml} do
    join = Enum.find(yaml["jobs"]["certify"]["steps"], &(&1["name"] == "Join the tailnet"))
    assert join["uses"] =~ ~r/^tailscale\/github-action@[0-9a-f]{40}$/
    assert join["with"]["tags"] == "tag:ae-certify"
    assert join["with"]["hostname"] == "ae-certify-${{ github.run_id }}"
    refute Map.has_key?(join["with"], "authkey")
    refute Map.has_key?(join["with"], "oauth-secret")
  end

  test "the file names no address or host: they are the environment's", %{text: text} do
    refute text =~ ~r/\b100\.\d+\.\d+\.\d+\b/
    refute text =~ ~r/\b192\.168\./
    refute text =~ "ts.net"
    refute text =~ ~r/runpod/i
  end
end
