defmodule AshEnterprise.Induction.Artifact do
  @moduledoc """
  Files a search winner as a governed DMN table proposal — the artifact gate
  (synthesis plan Phase 2; ADR 0096, ADR 0079, ADR 0058).

  `propose_from_search/2` takes the `{:ok, result}` an `AshInduction.Search`
  run returns, encodes the best candidate to DMN XML, digests the cases it
  was scored on, and files the whole lineage — seed, honest search stats,
  scores, the Gate 0 split manifest when the cases carry one, and the
  advisory posterior's out-of-model share — as an
  `AshEnterprise.SystemOne.DmnTableProposal`. Nothing here activates: the
  proposal is filed proposed, and a person decides through the resource's
  person-gated actions.

  The baseline hash is filled from the key's latest definition when the
  caller does not pass one, so the proposal names what it amends.
  """

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.SystemOne.DmnTableProposal

  require Ash.Query

  @doc """
  Files the search's best candidate as a proposal.

  Required opts: `:decision_key`, `:tenant`, `:cases` (the non-empty case
  list the search scored — the lineage's evidence). Optional: `:name`
  (defaults to the key), `:proposer` (defaults to the kernel and its
  version), `:baseline_content_hash` (defaults to the key's latest
  definition), `:split_manifest`, `:posterior_unknown_share`, `:actor`.
  """
  @spec propose_from_search({:ok, map()} | {:error, term()}, keyword()) ::
          {:ok, DmnTableProposal.t()} | {:error, term()}
  def propose_from_search({:error, error}, _opts), do: {:error, error}

  def propose_from_search({:ok, result}, opts) when is_map(result) do
    with {:ok, best} <- best_candidate(result),
         {:ok, xml} <- encode(best),
         :ok <- cases_present(opts) do
      file(xml, best, result, opts)
    end
  end

  defp best_candidate(%{candidates: [best | _]}), do: {:ok, best}
  defp best_candidate(%{candidates: []}), do: {:error, :no_candidates}

  defp encode(best) do
    case Boxic.DMN.encode_xml(best.candidate) do
      {:ok, xml} -> {:ok, xml}
      {:error, error} -> {:error, {:artifact_does_not_encode, inspect(error, limit: 30)}}
    end
  end

  defp cases_present(opts) do
    if match?([_ | _], opts[:cases]), do: :ok, else: {:error, :empty_cases}
  end

  defp file(xml, best, result, opts) do
    tenant = Keyword.fetch!(opts, :tenant)
    decision_key = Keyword.fetch!(opts, :decision_key)

    input = %{
      decision_key: decision_key,
      name: Keyword.get(opts, :name, decision_key),
      xml: xml,
      baseline_content_hash:
        Keyword.get(opts, :baseline_content_hash) || latest_hash(decision_key, tenant),
      proposer: Keyword.get(opts, :proposer) || default_proposer(),
      search_seed: result.seed,
      search_stats: stats(result),
      scores: scores(best),
      cases_digest: cases_digest(opts[:cases]),
      split_manifest: opts[:split_manifest],
      posterior_unknown_share: opts[:posterior_unknown_share]
    }

    DmnTableProposal
    |> Ash.Changeset.for_create(:propose, input, tenant: tenant, actor: opts[:actor])
    |> Ash.create()
  end

  defp stats(result) do
    %{
      "evaluations" => result.evaluations,
      "pruned" => result.pruned,
      "invalid" => result.invalid,
      "crashed" => result.crashed,
      "generations_run" => result.generations_run,
      "stop_reason" => to_string(result.stop_reason),
      "crashed_proposers" => result.crashed_proposers
    }
  end

  defp scores(best) do
    %{
      "error" => best.error_score,
      "complexity" => best.complexity_score,
      "structural" => best.structural_score,
      "total" => best.total_score,
      "pair_scores" => best.pair_scores,
      "winner_proposer" => to_string(best.proposer),
      "generation" => best.generation
    }
  end

  @doc """
  SHA-256 over the canonical form of the case list: each case inspected in
  full, sorted, joined by newlines. Deterministic in content, indifferent to
  order — the same evidence gives the same digest.
  """
  @spec cases_digest([term()]) :: String.t()
  def cases_digest(cases) do
    canonical =
      cases
      |> Enum.map(&inspect(&1, limit: :infinity, printable_limit: :infinity))
      |> Enum.sort()
      |> Enum.join("\n")

    "sha256:" <> Base.encode16(:crypto.hash(:sha256, canonical), case: :lower)
  end

  defp latest_hash(decision_key, tenant) do
    Definition
    |> Ash.Query.filter(key == ^decision_key)
    |> Ash.Query.sort(version: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one(authorize?: false, tenant: tenant)
    |> case do
      {:ok, %Definition{content_hash: hash}} -> hash
      _ -> nil
    end
  end

  defp default_proposer, do: "AshInduction.Search #{Application.spec(:ash_induction, :vsn)}"
end
