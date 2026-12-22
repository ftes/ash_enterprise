defmodule AshEnterprise.Induction.MappingOps do
  @moduledoc """
  Phase 1 of the induction programme (ADR 0096): recovers which closed
  mapping operator turns a field's recorded source values into its recorded
  target values — purely advisory, purely read-only.

  Given `{source_value, target_value}` pairs observed for one target field,
  the search enumerates the argument-closed subset of `AshMdm.Mapping.Evaluator`'s
  operator vocabulary (the argument-free ops, `case` with its two modes,
  `parse_decimal`, and `parse_date` with its three orders), evaluates every
  candidate through the evaluator's own public `run/3` — the IR's checker is
  the sandbox, so what ranks is what would run — and ranks the survivors
  with the kernel's posterior, whose out-of-model share stays honest: a
  target no operator reaches hands its mass to "none of the above".

  What this is not: a chain synthesizer (rules do not chain — composition
  beyond one operator is a package change, exactly the closed vocabulary's
  discipline), a regex or date-format synthesizer (unbounded argument
  spaces stay out), and never a writer. A recovered operator becomes a
  mapping only through the existing proposal path — a person drafts,
  reviews and activates (MDM-8, ADR 0047, ADR 0079).
  """

  alias AshEnterprise.Induction.MappingOps.EnumerateOps
  alias AshEnterprise.Induction.MappingOps.MiningOps
  alias AshEnterprise.Induction.MappingOps.Scorer
  alias AshEnterprise.Induction.MappingOps.Space

  @op_grid [
    {"identity", %{}},
    {"trim", %{}},
    {"collapse_whitespace", %{}},
    {"fold_accents", %{}},
    {"case", %{"mode" => "down"}},
    {"case", %{"mode" => "up"}},
    {"parse_decimal", %{}},
    {"parse_date", %{}},
    {"parse_date", %{"order" => "mdy"}},
    {"parse_date", %{"order" => "dmy"}}
  ]

  @search_defaults [
    max_generations: 1,
    early_stop_rounds: 0,
    per_case_elitism?: false,
    top_k_total: 10
  ]

  @doc """
  Ranks the closed operator vocabulary against recorded `{source, target}`
  pairs for one target field.

  Returns `{:ok, %{candidates: candidates, posterior: posterior, stats:
  stats, advisory?: true}}` where each candidate carries the mapping rule
  map (ready for a person to file), its total score (`0` means the operator
  reproduced every recorded pair exactly), and the pair scores; or
  `{:error, term}` for empty or malformed pairs.

  Options forward to `AshInduction.search/5` (`:seed`, `:max_evaluations`,
  `:top_k`); the search itself is one generation of exhaustive enumeration
  over the argument-closed grid, so `top_k` ranking is exact for this space.

  `:mining` (a corpus from `AshEnterprise.Induction.Mining.load/2`) runs the
  mined operators first: an exact fit ends the search, a miss falls back to
  the exhaustive grid and the answer is the one the grid would give. The
  result carries `:mining` (`%{"hit" => boolean, "corpus_digest" => …}`)
  whenever a corpus was used, so the lineage says what trained the prior.
  """
  @spec propose_field_op([{term(), term()}], keyword()) ::
          {:ok,
           %{
             candidates: [map()],
             posterior: AshInduction.Posterior.t(),
             stats: map(),
             advisory?: true
           }}
          | {:error, term()}
  def propose_field_op(pairs, opts \\ [])

  def propose_field_op([], _opts), do: {:error, :empty_pairs}

  def propose_field_op(pairs, opts) when is_list(pairs) do
    if Enum.all?(pairs, &match?({_, _}, &1)) do
      case Keyword.get(opts, :mining) do
        %{prior: prior} = corpus when is_list(prior) -> amortized(pairs, corpus, opts)
        _other -> exhaustive(pairs, opts)
      end
    else
      {:error, :malformed_pairs}
    end
  end

  def propose_field_op(other, _opts), do: {:error, {:not_a_list, other}}

  defp exhaustive(pairs, opts) do
    search_opts =
      @search_defaults
      |> Keyword.merge(Keyword.take(opts, [:seed, :max_evaluations]))
      |> Keyword.put(:context, %{op_grid: @op_grid})

    with {:ok, result} <-
           AshInduction.search(Space, [EnumerateOps], Scorer, pairs, search_opts) do
      {:ok, build_result(result, pairs, opts)}
    end
  end

  # The mined prior first: one generation over the corpus's operators only.
  # An exact fit ends the search; anything less falls back to the exhaustive
  # grid, so a prior can cost at most its own size in evaluations and never
  # changes the answer the grid would give.
  defp amortized(pairs, corpus, opts) do
    search_opts =
      @search_defaults
      |> Keyword.merge(Keyword.take(opts, [:seed, :max_evaluations]))
      |> Keyword.put(:context, %{op_grid: @op_grid, mining_prior: corpus.prior})

    with {:ok, result} <- AshInduction.search(Space, [MiningOps], Scorer, pairs, search_opts) do
      case mined_hit(result) do
        true ->
          {:ok,
           result
           |> build_result(pairs, opts)
           |> Map.put(:mining, %{"hit" => true, "corpus_digest" => corpus.digest})}

        false ->
          grid_fallback(pairs, opts, corpus)
      end
    end
  end

  # Only a MINED candidate that fits counts as a hit: the root (identity)
  # is always evaluated and may fit, and that is the grid's answer, not the
  # corpus's. Candidates carry the proposer module; the root is `:root`.
  defp mined_hit(result),
    do: Enum.any?(result.candidates, &(&1.proposer != :root and &1.error_score == 0))

  defp grid_fallback(pairs, opts, corpus) do
    with {:ok, result} <- exhaustive(pairs, opts) do
      {:ok, Map.put(result, :mining, %{"hit" => false, "corpus_digest" => corpus.digest})}
    end
  end

  defp build_result(result, pairs, opts) do
    top_k = Keyword.get(opts, :top_k, 20)
    ranked = Enum.take(result.candidates, top_k)

    candidates =
      Enum.map(ranked, fn entry ->
        %{
          rule: Space.rule(entry.candidate),
          total_score: entry.total_score,
          pair_scores: entry.pair_scores,
          exact?: entry.error_score == 0
        }
      end)

    # Only an operator that reproduced every recorded pair exactly earns
    # probability mass; the chance-level dummy is what "no better than a
    # coin per pair" scores, so every worse-than-chance candidate is the
    # out-of-model share by definition — the grid is exhaustive, and a field
    # with no exact fit has no explanation, not a bad one.
    exact = Enum.filter(ranked, &(&1.error_score == 0))

    entries =
      if exact == [] do
        []
      else
        Enum.map(exact, &%{candidate: &1.candidate, key: &1.key, score: &1.total_score})
      end

    posterior =
      AshInduction.Posterior.compute(
        entries,
        top_k: top_k,
        temperature: 1.0,
        dummy_score: 0.5 * length(pairs)
      )

    %{
      candidates: candidates,
      posterior: posterior,
      stats: %{
        pairs: length(pairs),
        evaluated: result.evaluations,
        crashed: result.crashed,
        grid: length(@op_grid)
      },
      advisory?: true
    }
  end

  @doc """
  Runs the search for one target field and RECORDS the answer on the
  mapping's proposal provenance (`AshEnterprise.Mdm.MappingProposal`, stage
  `:deterministic_only`) — the same row an LLM proposal lands on, so a person
  reviewing the mapping sees what the search said beside everything else
  they were shown. Requires actor and tenant: the create runs under the
  caller's grants, and drafting is the last thing this module does — the
  draft is activated, edited or rejected by a person.
  """
  @spec file_proposal(String.t(), [{term(), term()}], keyword()) ::
          {:ok, AshEnterprise.Mdm.MappingProposal.t()} | {:error, term()}
  def file_proposal(mapping_id, pairs, opts \\ [])
      when is_binary(mapping_id) and is_list(pairs) do
    tenant = Keyword.fetch!(opts, :tenant)
    actor = Keyword.fetch!(opts, :actor)

    with {:ok, result} <- propose_field_op(pairs, opts) do
      posterior = result.posterior

      raw = %{
        "candidates" =>
          Enum.map(result.candidates, fn c ->
            %{"rule" => c.rule, "total_score" => c.total_score, "exact" => c.exact?}
          end),
        "pairs" => result.stats.pairs,
        "posterior" => %{
          "unknown_share" => posterior.unknown_share,
          "calibrated" => false
        }
      }

      # The corpus digest rides onto anything it trained (the synthesis
      # plan §7's corpora separation): a person reviewing the proposal can
      # tell a mined-first search from an exhaustive one and which corpus
      # it drew on.
      raw =
        case Map.get(result, :mining) do
          nil -> raw
          mining -> Map.put(raw, "mining", mining)
        end

      AshEnterprise.Mdm.MappingProposal
      |> Ash.Changeset.for_create(:record, %{
        mapping_id: mapping_id,
        stage: :deterministic_only,
        raw: raw
      })
      |> Ash.create(tenant: tenant, actor: actor)
    end
  end

  @doc "The argument-closed operator grid this search enumerates."
  @spec op_grid() :: [{String.t(), map()}]
  def op_grid, do: @op_grid
end
