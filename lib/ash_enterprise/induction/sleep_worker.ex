defmodule AshEnterprise.Induction.SleepWorker do
  @moduledoc """
  The sleep pass of the wake/sleep loop (the synthesis plan's S3, second
  half): one scheduled, bounded consolidation over the corpora the wake
  half filled.

  * **Wake** is everything that already records — `LawOutcomes` writing the
    hit ledger and the baseline, `GateOutcomes` writing settled tool calls.
    None of it reads the live tree at mining time; the corpus is the whole
    world, which is the phase's kill criterion.
  * **Sleep** is this job: per law id and for the gate corpus, one
    checkpointed walk (`Research.run!`) seeded deterministically from the
    pass date; the winner — a candidate better than the walk's root, on the
    optimise side of the Gate 0 split — is measured on the held-out side
    and, when it clears the precision bar, filed as an ADR 0079 proposal
    (`LawProposal` / `GateProposal`). A person confirms or rejects; nothing
    here registers anywhere.

  Three memories keep the pass from repeating itself:

    * **Rejection memory** — a candidate whose canonical key a person
      rejected, or a refutation recorded against (`Refutations`), is never
      re-filed.
    * **Open-proposal memory** — a candidate already proposed or confirmed
      is not proposed twice; the pass is idempotent for a given date,
      because the seed derives from the date and the dedupe is by digest.
    * **The bar** — a winner that does not clear the held-out precision bar
      is not filed; the corpus stays and nothing else happens.

  ## A deliberate new search

  `rederive/3` is the one walk a person starts (`AshEnterprise.Induction.Rederivation`): a
  finished walk's search again, for one refuted candidate. It files that candidate or
  nothing. A recorded refutation does not stop it; a person's rejection, an open proposal
  and the bar do, as on any pass.

  A tenant-less run fans out to `config :ash_enterprise,
  :induction_sleep_tenants` — the pass is per tenant because every corpus
  is.
  """

  use Oban.Worker,
    queue: :induction,
    max_attempts: 1,
    unique: [
      period: 3_600,
      states: [:available, :scheduled, :executing, :retryable],
      keys: [:date, :tenant]
    ]

  require Logger

  require Ash.Query

  alias AshAgentTools.Laws.Induction

  alias AshEnterprise.Induction.{
    GateOutcomes,
    GateSnapshot,
    GateSpace,
    LawOutcomes,
    Refutations,
    Research,
    ReviewSpace
  }

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.{GateProposal, LawDetectorOutcome, LawProposal}
  alias Boxic.DMN

  @precision_bar GateOutcomes.precision_bar()

  @impl true
  def perform(%Oban.Job{args: args}) do
    case args["tenant"] do
      nil -> fan_out(args)
      tenant -> sleep_pass(tenant, args)
    end
  end

  # The cron has no tenant; the corpora do. One job per configured tenant.
  defp fan_out(args) do
    tenants = Application.get_env(:ash_enterprise, :induction_sleep_tenants, [])

    Enum.each(tenants, fn tenant ->
      %{"date" => args["date"], "tenant" => tenant}
      |> new()
      |> Oban.insert()
    end)

    :ok
  end

  defp sleep_pass(tenant, args) do
    date = args["date"] || Date.to_iso8601(Date.utc_today())
    max_generations = args["max_generations"] || 4

    laws =
      Enum.reduce(law_ids(tenant), %{filed: 0, suppressed: 0, under_bar: 0}, fn law_id, acc ->
        step = mine_law(law_id, date, max_generations, tenant)

        %{
          filed: acc.filed + step.filed,
          suppressed: acc.suppressed + step.suppressed,
          under_bar: acc.under_bar + step.under_bar
        }
      end)

    gate = mine_gate(date, max_generations, tenant)

    Logger.info(
      "sleep pass #{date}: laws #{laws.filed} filed, #{laws.suppressed} suppressed, " <>
        "#{laws.under_bar} under the bar; gate #{gate.filed} filed, #{gate.suppressed} " <>
        "suppressed, #{gate.under_bar} under the bar"
    )

    :ok
  end

  # --- laws ---

  defp law_ids(tenant) do
    LawDetectorOutcome
    |> Ash.Query.select([:law_id])
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> Enum.map(& &1.law_id)
    |> Enum.uniq()
  end

  defp law_cases(law_id, tenant) do
    rows = LawOutcomes.corpus(law_id, tenant: tenant)
    splits = LawOutcomes.split_files(Enum.map(rows, & &1.file))

    rows
    |> Enum.filter(&(Map.fetch!(splits, &1.file) == :optimise))
    |> Enum.map(fn row ->
      %{line_text: row.line_text, outcome: row.outcome, file: row.file, law_id: row.law_id}
    end)
  end

  defp mine_law(law_id, date, max_generations, tenant) do
    cases = law_cases(law_id, tenant)

    if pass_done?("laws", "sleep-#{date}-laws-#{law_id}", tenant) do
      # The pass for this date already walked this law to completion; a
      # re-run neither resumes it nor re-files its winner. A pass that
      # crashed mid-walk leaves a :running checkpoint and resumes below.
      %{filed: 0, suppressed: 0, under_bar: 0}
    else
      do_mine_law(law_id, date, max_generations, tenant, cases)
    end
  end

  defp walk_law(law_id, run_ref, seed, max_generations, tenant, cases) do
    Research.run!(Induction.Space, [Induction.Proposers], Induction.Scorer, cases,
      space: "laws",
      run_ref: run_ref,
      seed: seed,
      max_generations: max_generations,
      cases_digest: LawOutcomes.corpus_digest(cases),
      tenant: tenant,
      context: %{law_id: law_id, tier: :likely, paths: [], proposals_per_generation: 16}
    )
  end

  defp do_mine_law(law_id, date, max_generations, tenant, cases) do
    with {:ok, result} <-
           walk_law(
             law_id,
             "sleep-#{date}-laws-#{law_id}",
             seed(date, "laws", law_id),
             max_generations,
             tenant,
             cases
           ),
         winner when winner != nil <- better_than_root(result) do
      held_out = LawOutcomes.held_out_measure(winner.candidate.pattern, law_id, tenant: tenant)
      detector = detector_spec(winner.candidate, law_id)

      # The memory key must be the proposal's own digest: what
      # `CompileDetector` derives from the atomized spec, not the
      # JSON-keyed twin that gets filed.
      digest =
        detector
        |> atomize_spec()
        |> AshAgentTools.Laws.Induction.Space.canonical_key()

      memory = proposal_memory("laws", tenant)
      open = open_law_digests(law_id, tenant)

      cond do
        MapSet.member?(memory, digest) ->
          %{filed: 0, suppressed: 1, under_bar: 0}

        MapSet.member?(open, digest) ->
          %{filed: 0, suppressed: 0, under_bar: 0}

        under_bar?(held_out) ->
          %{filed: 0, suppressed: 0, under_bar: 1}

        true ->
          file_law(
            detector,
            held_out,
            winner,
            result,
            LawOutcomes.corpus_digest(cases),
            "sleep #{date}",
            tenant
          )
      end
    else
      _ -> %{filed: 0, suppressed: 0, under_bar: 0}
    end
  end

  defp detector_spec(candidate, law_id) do
    %{
      "law_id" => law_id,
      "kind" => to_string(candidate[:kind] || :line),
      "tier" => to_string(candidate[:tier] || :likely),
      "pattern" => to_string(candidate[:pattern]),
      "paths" => Enum.map(candidate[:paths] || [], &to_string/1)
    }
  end

  # The atom-keyed twin of the filed spec: exactly what
  # `LawProposal.Changes.CompileDetector` canonicalizes, so a key computed
  # here and a key stored on a proposal are the same term.
  defp atomize_spec(detector) do
    %{
      law_id: detector["law_id"],
      kind: String.to_existing_atom(detector["kind"]),
      tier: String.to_existing_atom(detector["tier"]),
      pattern: detector["pattern"],
      paths: detector["paths"]
    }
  end

  defp file_law(detector, held_out, winner, result, corpus_digest, origin, tenant) do
    LawProposal
    |> Ash.Changeset.for_create(:propose, %{
      law_id: detector["law_id"],
      detector: detector,
      corpus_digest: corpus_digest,
      held_out: atomless(held_out),
      proposer: "AshInduction.Search #{Application.spec(:ash_induction, :vsn)} (#{origin})",
      search_seed: result[:seed] || 0,
      search_stats:
        atomless(
          Map.take(result, [
            :evaluations,
            :pruned,
            :invalid,
            :crashed,
            :generations_run,
            :stop_reason
          ])
        ),
      scores:
        atomless(%{
          error: winner.error_score,
          complexity: winner.complexity_score,
          total: winner.total_score
        })
    })
    |> Ash.create!(actor: SystemActor.process(), tenant: tenant)

    %{filed: 1, suppressed: 0, under_bar: 0}
  end

  defp open_law_digests(law_id, tenant) do
    LawProposal
    |> Ash.Query.filter(law_id == ^law_id and status in [:proposed, :confirmed])
    |> Ash.Query.select([:detector_digest])
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> MapSet.new(& &1.detector_digest)
  end

  # --- gate ---

  defp mine_gate(date, max_generations, tenant) do
    if pass_done?("gate", "sleep-#{date}-gate", tenant) do
      %{filed: 0, suppressed: 0, under_bar: 0}
    else
      do_mine_gate(date, max_generations, tenant)
    end
  end

  defp walk_gate(root, run_ref, seed, max_generations, tenant, cases) do
    Research.run!(
      GateSpace,
      [AshDecisions.Induction.Proposers],
      AshDecisions.Induction.Scorer,
      cases,
      Keyword.merge(
        [
          space: "gate",
          run_ref: run_ref,
          seed: seed,
          max_generations: max_generations,
          cases_digest: GateOutcomes.corpus_digest(cases),
          tenant: tenant,
          context: %{
            decision: "Gate",
            model: root,
            baseline_rule_count: AshDecisions.Induction.Space.rule_count(root, "Gate"),
            allowed_values: GateOutcomes.allowed_values(),
            proposals_per_generation: 8
          }
        ],
        GateSnapshot.opts()
      )
    )
  end

  defp do_mine_gate(date, max_generations, tenant) do
    with {:ok, root} <- GateOutcomes.root_model(),
         rows <- GateOutcomes.corpus(tenant: tenant),
         false <- rows == [],
         cases <- GateOutcomes.cases(rows, root),
         {:ok, result} <-
           walk_gate(
             root,
             "sleep-#{date}-gate",
             seed(date, "gate", "gate"),
             max_generations,
             tenant,
             cases
           ),
         winner when winner != nil <- better_than_root(result) do
      held_out = GateOutcomes.held_out_measure(winner.candidate, rows)
      digest = AshDecisions.Induction.Space.canonical_key(winner.candidate)

      memory = proposal_memory("gate", tenant)
      open = open_gate_digests(tenant)

      cond do
        MapSet.member?(memory, digest) ->
          %{filed: 0, suppressed: 1, under_bar: 0}

        MapSet.member?(open, digest) ->
          %{filed: 0, suppressed: 0, under_bar: 0}

        under_bar?(held_out) ->
          %{filed: 0, suppressed: 0, under_bar: 1}

        true ->
          file_gate(
            winner,
            held_out,
            result,
            GateOutcomes.corpus_digest(cases),
            root,
            "sleep #{date}",
            tenant
          )
      end
    else
      _ -> %{filed: 0, suppressed: 0, under_bar: 0}
    end
  end

  defp file_gate(winner, held_out, result, corpus_digest, root, origin, tenant) do
    {:ok, xml} = DMN.encode_xml(winner.candidate)

    GateProposal
    |> Ash.Changeset.for_create(:propose, %{
      base_digest: AshDecisions.Induction.Space.canonical_key(root),
      xml: xml,
      corpus_digest: corpus_digest,
      held_out: atomless(held_out),
      proposer: "AshInduction.Search #{Application.spec(:ash_induction, :vsn)} (#{origin})",
      search_seed: result[:seed] || 0,
      search_stats:
        atomless(
          Map.take(result, [
            :evaluations,
            :pruned,
            :invalid,
            :crashed,
            :generations_run,
            :stop_reason
          ])
        ),
      scores:
        atomless(%{
          error: winner.error_score,
          complexity: winner.complexity_score,
          total: winner.total_score
        })
    })
    |> Ash.create!(actor: SystemActor.process(), tenant: tenant)

    %{filed: 1, suppressed: 0, under_bar: 0}
  end

  # --- one candidate, again ---

  @max_generations 4

  @doc """
  Runs the search `rederivation` asks for, `reviewed` again, and files its candidate when the
  search found it. Answers `:filed`, or why nothing was filed.

  What to file is read back from the finished walk, so a retry after the walk files what it
  found and walks no second time.
  """
  @spec rederive(
          AshEnterprise.Induction.Rederivation.t(),
          AshEnterprise.SystemOne.InductionCheckpoint.t(),
          Ash.UUID.t()
        ) ::
          {:ok, :filed | :not_found | :rejected | :already_open | :under_bar} | {:error, term()}
  def rederive(rederivation, reviewed, tenant) do
    %{space: space, run_ref: run_ref} = rederivation

    with {:ok, [%{candidate: topic} | _]} <- ReviewSpace.candidates(reviewed),
         :ok <- walk_again(space, run_ref, reviewed, topic, tenant),
         {:ok, %{status: :completed} = walk} <-
           SystemOne.induction_checkpoint_for_ref(space, run_ref,
             authorize?: false,
             tenant: tenant
           ),
         {:ok, candidates} <- ReviewSpace.candidates(walk) do
      file_again(rederivation, walk, candidates, tenant)
    else
      {:ok, _unfinished} -> {:error, :walk_not_completed}
      {:error, error} -> {:error, error}
    end
  end

  defp walk_again(space, run_ref, reviewed, topic, tenant) do
    generations = max(reviewed.generation, @max_generations)

    if pass_done?(space, run_ref, tenant) do
      :ok
    else
      with {:ok, _result} <-
             walk_space(space, run_ref, reviewed.seed, generations, topic, tenant),
           do: :ok
    end
  end

  defp walk_space("laws", run_ref, seed, generations, %{law_id: law_id}, tenant),
    do: walk_law(law_id, run_ref, seed, generations, tenant, law_cases(law_id, tenant))

  defp walk_space("gate", run_ref, seed, generations, _topic, tenant) do
    with {:ok, root} <- GateOutcomes.root_model() do
      cases = [tenant: tenant] |> GateOutcomes.corpus() |> GateOutcomes.cases(root)
      walk_gate(root, run_ref, seed, generations, tenant, cases)
    end
  end

  defp file_again(%{space: space, candidate_key: key} = rederivation, walk, candidates, tenant) do
    root = Enum.find(candidates, & &1.root?)

    found =
      Enum.find(candidates, fn candidate ->
        candidate.key == key and not candidate.root? and
          (root == nil or candidate.score < root.score)
      end)

    cond do
      found == nil ->
        {:ok, :not_found}

      MapSet.member?(rejected(space, tenant), key) ->
        {:ok, :rejected}

      MapSet.member?(open_digests(space, found, tenant), key) ->
        {:ok, :already_open}

      true ->
        winner = %{
          candidate: found.candidate,
          error_score: found.error_score,
          complexity_score: found.complexity_score,
          total_score: found.score
        }

        result = %{
          seed: walk.seed,
          evaluations: walk.state["evaluations"],
          pruned: walk.state["pruned"],
          invalid: walk.state["invalid"],
          crashed: walk.state["crashed_count"],
          generations_run: walk.state["generations_run"],
          stop_reason: walk.stop_reason
        }

        file_space(space, winner, result, "rederive #{rederivation.id}", tenant)
    end
  end

  defp open_digests("laws", %{candidate: %{law_id: law_id}}, tenant),
    do: open_law_digests(law_id, tenant)

  defp open_digests("gate", _found, tenant), do: open_gate_digests(tenant)

  defp file_space("laws", %{candidate: %{law_id: law_id} = candidate} = winner, result, origin, t) do
    held_out = LawOutcomes.held_out_measure(candidate.pattern, law_id, tenant: t)

    if under_bar?(held_out) do
      {:ok, :under_bar}
    else
      digest = LawOutcomes.corpus_digest(law_cases(law_id, t))
      file_law(detector_spec(candidate, law_id), held_out, winner, result, digest, origin, t)
      {:ok, :filed}
    end
  end

  defp file_space("gate", winner, result, origin, tenant) do
    rows = GateOutcomes.corpus(tenant: tenant)
    held_out = GateOutcomes.held_out_measure(winner.candidate, rows)

    with {:measured, false} <- {:measured, under_bar?(held_out)},
         {:ok, root} <- GateOutcomes.root_model() do
      digest = rows |> GateOutcomes.cases(root) |> GateOutcomes.corpus_digest()
      file_gate(winner, held_out, result, digest, root, origin, tenant)
      {:ok, :filed}
    else
      {:measured, true} -> {:ok, :under_bar}
      {:error, error} -> {:error, error}
    end
  end

  # --- shared seams ---

  # The best proposed candidate, or nil when every candidate was the walk's
  # own root: the pass never files what the walk did not improve on.
  defp better_than_root(result) do
    root_score =
      result.candidates
      |> Enum.find(&(&1.proposer == :root))
      |> case do
        nil -> nil
        root -> root.total_score
      end

    result.candidates
    |> Enum.reject(&(&1.proposer == :root))
    |> Enum.find(fn candidate ->
      root_score == nil or candidate.total_score < root_score
    end)
  end

  defp under_bar?(held_out) do
    held_out.precision == nil or held_out.precision < @precision_bar
  end

  # A rejected canonical key never comes back, and neither does a refuted one.
  defp proposal_memory(space, tenant),
    do: MapSet.union(rejected(space, tenant), Refutations.keys(space, tenant))

  defp rejected("laws", tenant) do
    LawProposal
    |> Ash.Query.filter(status == :rejected)
    |> Ash.Query.select([:detector_digest])
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> MapSet.new(& &1.detector_digest)
  end

  defp rejected("gate", tenant) do
    GateProposal
    |> Ash.Query.filter(status == :rejected)
    |> Ash.Query.select([:model_digest])
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> MapSet.new(& &1.model_digest)
  end

  defp open_gate_digests(tenant) do
    GateProposal
    |> Ash.Query.filter(status in [:proposed, :confirmed])
    |> Ash.Query.select([:model_digest])
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> MapSet.new(& &1.model_digest)
  end

  # A pass date pins its walks: the same date derives the same seed, and a
  # checkpoint that already completed means the pass already ran — a re-run
  # is a no-op for that walk, not a fresh derivation of a second winner.
  defp pass_done?(space, run_ref, tenant) do
    case SystemOne.induction_checkpoint_for_ref(space, run_ref,
           authorize?: false,
           tenant: tenant,
           not_found_error?: false
         ) do
      {:ok, checkpoint} -> checkpoint != nil and checkpoint.status == :completed
      _ -> false
    end
  end

  defp seed(date, space, key) do
    :erlang.phash2({date, space, key}) |> abs() |> rem(2_147_483_647)
  end

  # Everything filed or stored travels through JSON: string keys only.
  defp atomless(%{} = map) do
    Map.new(map, fn {k, v} -> {to_string(k), atomless(v)} end)
  end

  defp atomless(v) when is_list(v), do: Enum.map(v, &atomless/1)
  defp atomless(v), do: v
end
