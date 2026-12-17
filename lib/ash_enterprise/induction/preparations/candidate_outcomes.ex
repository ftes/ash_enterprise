defmodule AshEnterprise.Induction.Preparations.CandidateOutcomes do
  @moduledoc """
  The rows of `AshEnterprise.Induction.CandidateOutcome`, made when the query runs, with the
  actor it runs as.
  """

  use Ash.Resource.Preparation

  alias Ash.Error.Query.InvalidArgument
  alias AshEnterprise.Induction.{CandidateOutcome, Reader, ReviewSpace}
  alias AshEnterprise.SystemOne

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      opts = [
        actor: get_in(query.context, [:private, :actor]),
        tenant: query.tenant,
        authorize?: true
      ]

      case rows(query.arguments, opts) do
        {:ok, rows} -> Ash.DataLayer.Simple.set_data(query, rows)
        {:error, error} -> Ash.Query.add_error(query, error)
      end
    end)
  end

  defp rows(%{space: space} = arguments, opts) do
    with {:ok, walk} <- Reader.walk(space, arguments[:run_ref], opts),
         opts = Keyword.put(opts, :tenant, walk.tenant),
         {:ok, cases} <- cases(walk, arguments[:case_refs]),
         {:ok, refutations} <- SystemOne.induction_refutations_for_space(space, opts),
         {:ok, filed} <- filed(space, opts) do
      refutations = Enum.group_by(refutations, & &1.canonical_key)

      {:ok,
       for %{dummy?: false} = entry <- walk.posterior.entries,
           review_case <- cases do
         cell(walk, entry, review_case, refutations[entry.key] || [], filed[entry.key])
       end}
    end
  end

  defp cases(walk, nil), do: {:ok, walk.cases}

  defp cases(walk, refs) do
    cases = Enum.filter(walk.cases, &(&1.ref in refs))

    if length(cases) == length(Enum.uniq(refs)) do
      {:ok, cases}
    else
      {:error,
       InvalidArgument.exception(
         field: :case_refs,
         message: "names a case the walk does not have",
         value: refs
       )}
    end
  end

  # The newest proposal of a key says how it stands.
  defp filed(space, opts) do
    %{resource: resource, key: key, at: at, status: status} = ReviewSpace.proposals(space)

    with {:ok, proposals} <-
           resource
           |> Ash.Query.select([key, :status, at])
           |> Ash.Query.sort([{at, :asc}, {:id, :asc}])
           |> Ash.read(opts),
         do: {:ok, Map.new(proposals, &{Map.fetch!(&1, key), Map.fetch!(status, &1.status)})}
  end

  defp cell(walk, entry, review_case, refutations, filed) do
    text =
      case Reader.answer(walk, review_case, entry.candidate) do
        {:ok, text} -> text
        {:error, _reason} -> nil
      end

    by_this_case = Enum.filter(refutations, &(&1.refuting_case_ref == review_case.ref))

    struct!(CandidateOutcome,
      id: "#{walk.run_ref}:#{entry.key}:#{review_case.ref}",
      space: walk.space,
      run_ref: walk.run_ref,
      candidate_key: entry.key,
      candidate_label: entry.candidate.label,
      rank: entry.index + 1,
      share: entry.probability,
      candidate_refuted: refutations != [],
      filed: filed,
      case_ref: review_case.ref,
      case_label: review_case.label,
      text: text,
      recorded: review_case.recorded,
      state: state(text, review_case),
      refuted: by_this_case != [],
      assurance: assurance(text, review_case, filed),
      receipt: %{
        result_digest: walk.result_digest,
        case_digest: review_case.digest,
        recorded_run: review_case.recorded_run,
        refutation_ids: Enum.map(by_this_case, & &1.id)
      }
    )
  end

  defp state(nil, _review_case), do: :unknown
  defp state(_text, %{status: :open}), do: :proposed
  defp state(text, %{recorded: text}), do: :agrees
  defp state(_text, _review_case), do: :contradicts

  defp assurance(text, review_case, filed) do
    for {fact, true} <- [
          evaluated: text != nil,
          recorded: review_case.recorded != nil,
          settled: review_case.status == :settled,
          confirmed: filed == :confirmed
        ],
        do: fact
  end
end
