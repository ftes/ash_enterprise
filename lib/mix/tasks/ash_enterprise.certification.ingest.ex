defmodule Mix.Tasks.AshEnterprise.Certification.Ingest do
  @shortdoc "Keeps a certifying run's runs and ingests its candidate for QA review"

  @moduledoc """
  On a deployment we operate: takes the output of a certifying run (the certify
  workflow's `certification` artifact, unpacked) into the operating tenant
  (`AshEnterprise.Acceptance.Certify.ingest/2`). The tenant must be an active
  organization of this deployment. The judge entries the candidate rests on are checked
  against it first (`ledger.jsonl`, every line, or the tenant's judgment ledger when the
  candidate was compiled into one); each run the candidate names is kept, and must hash
  to the digest the candidate gives it; then the ledger's entries are recorded in the
  tenant's judgment ledger (those it already holds are skipped) and the candidate is
  ingested, both or neither. Its review items wait on `/app/certification/review`.

      mix ash_enterprise.certification.ingest DIR --tenant <organization id> --author <email>

  `--author` is the person who started the certifying run: neither of the two QA
  signatures may be theirs. `--line` names the release line (default `main`).
  """

  use Mix.Task

  require Ash.Query

  alias AshEnterprise.Acceptance.Certify
  alias AshEnterprise.Mix.Helpers

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    {opts, args, _invalid} =
      OptionParser.parse(argv, strict: [tenant: :string, author: :string, line: :string])

    dir =
      case args do
        [dir] ->
          dir

        _ ->
          Mix.raise(
            "usage: mix ash_enterprise.certification.ingest DIR --tenant ID --author EMAIL"
          )
      end

    for key <- [:tenant, :author], is_nil(opts[key]), do: Mix.raise("--#{key} is required")

    # Repo only: no Oban, no endpoint (iron law #23).
    Helpers.boot_repo()

    author = author!(opts[:author])

    case Certify.ingest(dir, tenant: opts[:tenant], author_id: author.id, line: opts[:line]) do
      {:ok, candidate} ->
        ledger = candidate.__metadata__[:ledger] || %{imported: 0, held: 0}

        Mix.shell().info(
          "candidate #{candidate.id} of #{candidate.tree_commit} is #{candidate.status}: " <>
            "review it on /app/certification/review " <>
            "(#{ledger.imported} judge entries recorded, #{ledger.held} already held)"
        )

      {:error, message} ->
        Mix.raise("not ingested: " <> message)
    end
  end

  # Finding the person who started the run is not acting as them: their id is the
  # candidate's author, which the signatures are checked against.
  defp author!(email) do
    AshEnterprise.Accounts.User
    |> Ash.Query.filter(email == ^email)
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil -> Mix.raise("no person #{email}")
      user -> user
    end
  end
end
