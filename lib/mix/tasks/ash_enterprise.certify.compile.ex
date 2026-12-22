defmodule Mix.Tasks.AshEnterprise.Certify.Compile do
  @shortdoc "Compiles the acceptance criteria against a commit's recorded runs into a candidate"

  @moduledoc """
  The certify workflow's compile (`AshEnterprise.Acceptance.Certify.compile/2`): every
  run under `--runs` (the Journeys job's `journey-runs` artifact), the declared criteria
  and journeys, and the judge `config/runtime.exs` names, into `candidate.json` and the
  used runs under `--out`.

      mix ash_enterprise.certify.compile --runs DIR --commit <sha> --tree <tree sha> --out DIR
      mix ash_enterprise.certify.compile ... --tenant <organization id>

  Every decision and verdict is recorded before it is used. With `--tenant`, on a
  deployment we operate, in this application's judgment ledger
  (`AshEnterprise.SystemOne.Judgment`) in that tenant, by the system actor: the task then
  boots the repo, and refuses an id that is not an active organization of the deployment
  before anything is written. Without it, in `ledger.jsonl` under `--out`, and the task
  needs no database: the certify workflow's hosted runner holds none. The ingest checks
  that file against the candidate and records it in the deployment's judgment ledger.

  Exits 10 with `JUDGE_UNAVAILABLE stage=... reason=...` when the judge is unavailable
  (not configured, unreachable, a wrong canary or digest, a ledger that cannot write):
  nothing falls back and no candidate is written. Exits 1 on any other refusal.
  """

  use Mix.Task

  alias AshEnterprise.Acceptance.Certify
  alias AshEnterprise.Mix.Helpers

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    {opts, _args, _invalid} =
      OptionParser.parse(argv,
        strict: [runs: :string, commit: :string, tree: :string, out: :string, tenant: :string]
      )

    for key <- [:runs, :commit, :tree, :out],
        is_nil(opts[key]),
        do: Mix.raise("--#{key} is required")

    {:ok, _} = Application.ensure_all_started(:req)
    # Repo only, and only to record in the judgment ledger (iron law #23).
    if opts[:tenant], do: Helpers.boot_repo()

    case Certify.compile(opts[:runs],
           commit: opts[:commit],
           tree_id: opts[:tree],
           out: opts[:out],
           tenant: opts[:tenant]
         ) do
      {:ok, %{candidate: candidate, used: used, excluded: excluded}} ->
        Mix.shell().info("candidate #{candidate.digest} of #{opts[:commit]}")
        Enum.each(candidate.criteria, &Mix.shell().info("  #{&1["id"]}  #{&1["verdict"]}"))
        Mix.shell().info("runs used: #{length(used)}, excluded: #{length(excluded)}")

        Enum.each(excluded, fn e ->
          Mix.shell().info(
            "  excluded #{e["run_id"]} #{e["journey"]} #{e["locale"]}: " <>
              Enum.map_join(e["reasons"] || [], "; ", & &1["code"])
          )
        end)

      {:error, {:judge_unavailable, _stop} = refusal} ->
        Mix.shell().error(Certify.describe(refusal))
        exit({:shutdown, 10})

      {:error, message} ->
        Mix.shell().error("CERTIFY_COMPILE_REFUSED " <> Certify.describe(message))
        exit({:shutdown, 1})
    end
  end
end
