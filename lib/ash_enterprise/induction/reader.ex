defmodule AshEnterprise.Induction.Reader do
  @moduledoc """
  A finished walk, as one person may review it (ADR 0096).

  A walk scores every candidate on every case of its corpus, and a candidate is made of
  pieces of them. So a candidate, the order of the candidates, how they split over a case and
  how much doubt is left all say something about every one of those cases. A review is
  therefore whole or not given: the reader may read the walk and **each** case it could see,
  through those records' own primary reads, or is told that the walk holds a case they may
  not read. Never which, how many, or what was recorded for it.

  A walk the reader may not read, one of another organization and one that does not exist are
  the same answer: not found.

  The corpus is read once as the system, to know that nothing is missing from what the reader
  read. The walk's stored state holds all of its candidates, so no person reads that field; it
  is read here as the system, for a walk the reader has already read. Nothing of either leaves
  this module otherwise.

  This is not a policy check. It queries, and it runs in a read.
  """

  require Ash.Query

  alias Ash.Error.Query.{InvalidArgument, NotFound}
  alias AshEnterprise.Induction.ReviewSpace
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne.InductionCheckpoint
  alias AshInduction.Posterior

  @type walk :: %{
          space: String.t(),
          run_ref: String.t(),
          tenant: Ash.UUID.t(),
          seed: integer(),
          result_digest: String.t() | nil,
          candidates: [ReviewSpace.candidate()],
          cases: [ReviewSpace.review_case()],
          posterior: Posterior.t()
        }

  @doc """
  The finished walk `run_ref` of `space`, or the space's latest one for `nil`. `opts` are the
  reader's: `:actor`, `:tenant` and `:authorize?`.
  """
  @spec walk(String.t(), String.t() | nil, keyword()) :: {:ok, walk()} | {:error, term()}
  def walk(space, run_ref, opts) do
    with :ok <- reviewed(space),
         {:ok, checkpoint} <- checkpoint(space, run_ref, opts),
         {:ok, candidates} <- candidates(checkpoint),
         cases = ReviewSpace.cases(space, candidates, checkpoint.organization_id),
         :ok <- readable(space, cases, checkpoint, opts) do
      {:ok,
       %{
         space: space,
         run_ref: checkpoint.run_ref,
         tenant: checkpoint.organization_id,
         seed: checkpoint.seed,
         result_digest: checkpoint.result_digest,
         candidates: candidates,
         cases: cases,
         posterior: Posterior.compute(candidates)
       }}
    end
  end

  @doc "What a candidate of the walk answers for one of its cases."
  @spec answer(walk(), ReviewSpace.review_case(), ReviewSpace.candidate()) ::
          {:ok, String.t()} | {:error, term()}
  def answer(walk, review_case, candidate),
    do: ReviewSpace.answer(walk.space, review_case, candidate)

  defp reviewed(space) do
    if space in ReviewSpace.names(),
      do: :ok,
      else: {:error, invalid(:space, "names a space that keeps no walk to review", space)}
  end

  defp checkpoint(space, run_ref, opts) do
    query =
      InductionCheckpoint
      |> Ash.Query.filter(space == ^space and status == :completed)
      |> Ash.Query.sort(saved_at: :desc, id: :desc)
      |> Ash.Query.limit(1)
      |> Ash.Query.select([:id])

    query = if run_ref, do: Ash.Query.filter(query, run_ref == ^run_ref), else: query

    case Ash.read_one(query, opts) do
      {:ok, nil} ->
        {:error,
         NotFound.exception(
           primary_key: %{space: space, run_ref: run_ref},
           resource: InductionCheckpoint
         )}

      {:ok, %{id: id}} ->
        Ash.get(InductionCheckpoint, id, actor: SystemActor.process(), tenant: opts[:tenant])

      {:error, error} ->
        {:error, error}
    end
  end

  defp candidates(checkpoint) do
    with {:error, :malformed} <- ReviewSpace.candidates(checkpoint) do
      {:error,
       invalid(:run_ref, "names a walk whose stored result cannot be read", checkpoint.run_ref)}
    end
  end

  defp readable(space, cases, checkpoint, opts) do
    ids = Enum.map(cases, & &1.ref)

    with {:ok, rows} <-
           space
           |> ReviewSpace.case_resource()
           |> Ash.Query.filter(id in ^ids)
           |> Ash.Query.select([:id])
           |> Ash.read(opts) do
      if MapSet.equal?(MapSet.new(rows, & &1.id), MapSet.new(ids)),
        do: :ok,
        else:
          {:error,
           invalid(:run_ref, "names a walk over a case you may not read", checkpoint.run_ref)}
    end
  end

  defp invalid(field, message, value),
    do: InvalidArgument.exception(field: field, message: message, value: value)
end
