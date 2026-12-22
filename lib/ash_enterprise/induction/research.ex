defmodule AshEnterprise.Induction.Research do
  @moduledoc """
  The durable research harness (the synthesis plan's S4): a walk of
  `AshInduction.Search` that survives its process.

  `run!/4` is the entry. It opens or finds the walk's checkpoint row
  (`AshEnterprise.SystemOne.InductionCheckpoint`, one per space + run ref),
  saves a checkpoint after every generation (`:on_generation`), and resumes
  from the saved snapshot when a walk with the same `run_ref` comes back —
  a kill costs at most the generation that was mid-flight. Resume is
  bit-for-bit deterministic (the kernel derives proposer seeds from
  `(seed, generation, proposer)` and the snapshot restores frontier, seen
  keys and budgets), which is the harness's pass bar: a resumed walk
  reproduces the uninterrupted frontier exactly, or the harness is wrong.

  Completion marks the row (`:completed`, stop reason, a digest over the
  frontier's keys and scores). The row's `:save` action announces the two
  signals — `run_checkpointed` on every save, `run_completed` when a save
  carries a stop reason — with the row's own fields as the payloads. The
  signals carry references; the frontier stays in the row and the corpus.
  """

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.InductionCheckpoint

  @doc """
  Runs (or resumes) one research walk and returns `{:ok, result}` — the
  kernel's result map — or `{:error, term}`.

  Required opts: `:space` (the space name, e.g. `"laws"`), `:seed`,
  `:max_generations`. `:run_ref` defaults to a digest over space, seed and
  the `:cases_digest` option — pass it explicitly when a killed job must
  find the same walk. `:cases_digest` also feeds the default ref so two
  walks over different corpora never share a row. All other options pass
  through to `AshInduction.Search.run/5` (`:context`, `:early_stop_rounds`,
  `:max_evaluations`, `:proposer_cap`, `:concurrency`).
  """
  def run!(space, proposers, scorer, cases, opts) do
    space_name = Keyword.fetch!(opts, :space)
    seed = Keyword.fetch!(opts, :seed)
    run_ref = run_ref(space_name, seed, opts)
    max_generations = Keyword.fetch!(opts, :max_generations)
    tenant = Keyword.get(opts, :tenant)
    checkpoint = checkpoint_for(space_name, run_ref, seed, tenant)

    # The snapshot is plain data, but a space's candidates may be structs
    # the JSON round trip cannot carry (a DMN model, say). A walk that
    # needs it passes its codec; every other space travels as it is.
    encode = Keyword.get(opts, :snapshot_encode, &identity/1)
    decode = Keyword.get(opts, :snapshot_decode, &identity/1)

    search_opts =
      opts
      |> Keyword.drop([
        :space,
        :run_ref,
        :cases_digest,
        :tenant,
        :snapshot_encode,
        :snapshot_decode
      ])
      |> Keyword.merge(
        seed: seed,
        max_generations: max_generations,
        on_generation: fn snapshot ->
          save!(checkpoint, encode.(snapshot), :running, nil, nil, tenant)
        end
      )

    {search_opts, resumed} =
      case checkpoint.state do
        nil ->
          {search_opts, false}

        # The :map attribute round-trips through JSON, so the snapshot's
        # atom keys come back as strings. The kernel's snapshot vocabulary
        # is fixed (its own keys, the result fields, the space's candidate
        # keys), so existing-atom restoration is safe; unknown strings stay
        # strings. The space's decode runs first: markers become terms.
        state ->
          {Keyword.put(search_opts, :resume_state, state |> decode.() |> restore_snapshot()),
           true}
      end

    if resumed and checkpoint.generation >= max_generations do
      # Nothing to do: the walk already reached this stop generation. A
      # completed walk with MORE budget requested resumes normally below.
      {:error, {:walk_already_completed, run_ref}}
    else
      case AshInduction.Search.run(space, proposers, scorer, cases, search_opts) do
        {:ok, result} ->
          complete!(checkpoint, encode.(result.state), result, tenant)
          {:ok, result}

        {:error, {:invalid_resume_state, _}} ->
          # A snapshot the kernel refuses means a harness bug or a hand edit;
          # restart the walk from generation 0 rather than loop on it.
          restart!(checkpoint, tenant)
          run!(space, proposers, scorer, cases, Keyword.merge(opts, run_ref: run_ref <> ":r"))

        {:error, _} = error ->
          error
      end
    end
  end

  @doc """
  Keeps a walk this harness did not run, such as the match-rule search that
  `AshMdm.Learning` runs inside a proposal (`AshEnterprise.Mdm.MatchLearning`),
  so the review reads can read it back. Saves `snapshot` on the walk's row,
  opening it on the first save; a snapshot with `:stop_reason` completes it.
  Such a row is for review, never resumed: run the walk again instead.

  `snapshot` needs `:generations_run`, and `:seed` when it has one.
  """
  @spec keep!(String.t(), String.t(), map(), Ash.UUID.t()) :: InductionCheckpoint.t()
  def keep!(space, run_ref, snapshot, tenant) do
    checkpoint = checkpoint_for(space, run_ref, Map.get(snapshot, :seed, 0), tenant)

    case Map.get(snapshot, :stop_reason) do
      nil ->
        save!(checkpoint, snapshot, :running, nil, nil, tenant)

      reason ->
        save!(checkpoint, snapshot, :completed, to_string(reason), kept_digest(snapshot), tenant)
    end
  end

  # A kept walk's identity: its candidates and their scores, best first.
  defp kept_digest(%{evaluated: evaluated}) do
    identity =
      evaluated
      |> Enum.map(&{&1["candidate"], &1["total_score"], &1["error_score"]})
      |> Enum.sort_by(&{elem(&1, 1), :erlang.term_to_binary(elem(&1, 0))})

    "sha256:" <>
      Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(identity)), case: :lower)
  end

  # The snapshot's atom keys come back from the JSON round trip as strings;
  # restore them over the fixed vocabulary, keeping unknown strings as is.
  defp restore_snapshot(snapshot) when is_map(snapshot) do
    Map.new(snapshot, fn {k, v} -> {existing_atom(k), restore_value(v)} end)
  end

  defp restore_value(v) when is_map(v),
    do: Map.new(v, fn {k, x} -> {existing_atom(k), restore_value(x)} end)

  defp restore_value(v) when is_list(v), do: Enum.map(v, &restore_value/1)

  defp restore_value(v) when is_binary(v) do
    String.to_existing_atom(v)
  rescue
    _ -> v
  end

  defp restore_value(v), do: v

  defp existing_atom(k) when is_binary(k) do
    String.to_existing_atom(k)
  rescue
    _ -> k
  end

  defp existing_atom(v), do: v

  @doc "The digest over a frontier's canonical keys and scores: a completed walk's identity."
  def result_digest(result) do
    identity =
      Enum.map(result.candidates, fn candidate ->
        {candidate.key, candidate.total_score, candidate.error_score}
      end)

    "sha256:" <>
      Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(identity)), case: :lower)
  end

  defp run_ref(space_name, seed, opts) do
    Keyword.get_lazy(opts, :run_ref, fn ->
      cases_digest = Keyword.get(opts, :cases_digest, "no-cases")

      "sha256:"
      |> then(
        &Base.encode16(:crypto.hash(:sha256, "#{&1}#{space_name}:#{seed}:#{cases_digest}"),
          case: :lower
        )
      )
      |> then(&("walk-" <> &1))
    end)
  end

  defp checkpoint_for(space_name, run_ref, seed, tenant) do
    ref =
      SystemOne.induction_checkpoint_for_ref(space_name, run_ref,
        authorize?: false,
        tenant: tenant,
        not_found_error?: false
      )

    case ref do
      # not_found_error?: false answers a missing row with {:ok, nil}: the
      # first save of this ref opens the checkpoint.
      {:ok, nil} ->
        InductionCheckpoint
        |> Ash.Changeset.for_create(:open, %{
          space: space_name,
          run_ref: run_ref,
          seed: seed,
          recorded_by: recorded_by()
        })
        |> Ash.create!(actor: SystemActor.process(), tenant: tenant)

      {:ok, row} ->
        row

      {:error, error} ->
        raise Ash.Error.to_error_class(error)
    end
  end

  defp save!(checkpoint, snapshot, status, stop_reason, result_digest, tenant) do
    # The platform base is ash_events-versioned: every save bumps the
    # version, so a walk holding its row from the last save holds a stale
    # record. Reload by primary key before each save.
    checkpoint = Ash.reload!(checkpoint, authorize?: false, tenant: tenant)

    checkpoint
    |> Ash.Changeset.for_update(:save, %{
      generation: snapshot.generations_run,
      state: snapshot,
      status: status,
      stop_reason: stop_reason,
      result_digest: result_digest,
      recorded_by: recorded_by()
    })
    |> Ash.update!(actor: SystemActor.process(), tenant: tenant)
  end

  defp complete!(checkpoint, snapshot, result, tenant) do
    save!(
      checkpoint,
      snapshot,
      :completed,
      to_string(result.stop_reason),
      result_digest(result),
      tenant
    )
  end

  defp restart!(checkpoint, tenant) do
    checkpoint
    |> Ash.Changeset.for_update(:save, %{
      generation: 0,
      state: nil,
      status: :running,
      stop_reason: nil,
      result_digest: nil,
      recorded_by: recorded_by()
    })
    |> Ash.update!(actor: SystemActor.process(), tenant: tenant)
  end

  defp identity(x), do: x

  defp recorded_by, do: "AshInduction.Search #{Application.spec(:ash_induction, :vsn)}"
end
