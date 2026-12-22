defmodule AshEnterprise.Induction.Preparations.ReviewCases do
  @moduledoc """
  The rows of `AshEnterprise.Induction.ReviewCase`, made when the query runs, with the actor
  it runs as.
  """

  use Ash.Resource.Preparation

  alias AshEnterprise.Induction.{Disagreement, Reader, ReviewCase}

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      opts = [
        actor: get_in(query.context, [:private, :actor]),
        tenant: query.tenant,
        authorize?: true
      ]

      case Reader.walk(
             Ash.Query.get_argument(query, :space),
             Ash.Query.get_argument(query, :run_ref),
             opts
           ) do
        {:ok, walk} -> Ash.DataLayer.Simple.set_data(query, rows(walk))
        {:error, error} -> Ash.Query.add_error(query, error)
      end
    end)
  end

  defp rows(walk) do
    walk.cases
    |> Disagreement.rank(walk.posterior, &Reader.answer(walk, &1, &2))
    |> Enum.map(fn %{case: review_case} = ranked ->
      struct!(ReviewCase,
        id: "#{walk.run_ref}:#{review_case.ref}",
        space: walk.space,
        run_ref: walk.run_ref,
        case_ref: review_case.ref,
        subject_label: review_case.label,
        text: review_case.text,
        recorded: review_case.recorded,
        status: review_case.status,
        disagreement_entropy: ranked.entropy,
        dummy_share: ranked.dummy_share,
        posterior_summary: Enum.map(ranked.buckets, &summary/1),
        calibrated?: false
      )
    end)
  end

  defp summary(bucket) do
    %{
      answer: bucket.prediction,
      share: bucket.probability,
      candidates: Enum.count(bucket.candidate_indices, &is_integer/1)
    }
  end
end
