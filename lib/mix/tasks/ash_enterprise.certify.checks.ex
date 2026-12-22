defmodule Mix.Tasks.AshEnterprise.Certify.Checks do
  @shortdoc "Refuses a commit to certify unless main holds it and every required check passed"

  @moduledoc """
  The certify workflow's gate in (`AshEnterprise.Acceptance.ChecksGate`): a commit may be
  certified only when `main` contains it and every check `main`'s rules require, and the
  Journeys job, completed with success on it.

      GITHUB_TOKEN=... mix ash_enterprise.certify.checks --commit <sha> [--repo owner/name] [--github-output PATH]

  `--repo` defaults to `$GITHUB_REPOSITORY`, `--github-output` to `$GITHUB_OUTPUT`. On
  success it prints each check and writes `journeys_run_id` and `tree_id` to the output
  file; otherwise it prints `CERTIFY_REFUSED` with every problem and exits 3. It reads
  the GitHub API only; it calls no model and touches no database.
  """

  use Mix.Task

  alias AshEnterprise.Acceptance.ChecksGate

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    {opts, _args, _invalid} =
      OptionParser.parse(argv, strict: [commit: :string, repo: :string, github_output: :string])

    {:ok, _} = Application.ensure_all_started(:req)

    repo = opts[:repo] || System.get_env("GITHUB_REPOSITORY") || ""
    output = opts[:github_output] || System.get_env("GITHUB_OUTPUT")

    case ChecksGate.check(repo, opts[:commit], token: System.get_env("GITHUB_TOKEN")) do
      {:ok, passed} ->
        Enum.each(passed.checks, &Mix.shell().info("passed  #{&1}"))
        Mix.shell().info("journeys run #{passed.journeys_run_id}, tree #{passed.tree_id}")

        if output,
          do:
            File.write!(
              output,
              "journeys_run_id=#{passed.journeys_run_id}\ntree_id=#{passed.tree_id}\n",
              [:append]
            )

      {:error, problems} ->
        Mix.shell().error("CERTIFY_REFUSED #{opts[:commit]}")
        Enum.each(problems, &Mix.shell().error("  " <> &1))
        exit({:shutdown, 3})
    end
  end
end
