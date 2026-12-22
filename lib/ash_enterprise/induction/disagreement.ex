defmodule AshEnterprise.Induction.Disagreement do
  @moduledoc """
  The disagreement queue, as advisory metadata only (the synthesis plan's
  Application A alignment; ADR 0096 red line).

  When the surviving candidates disagree on a recorded case, a person's
  attention is worth more there than on cases everyone agrees on. `rank/4`
  scores each case with the kernel's `AshInduction.Posterior.
  disagreement_entropy/1` over the candidates' pooled predictions and
  returns the cases highest-entropy first.

  What this never does: it never gates an outcome, never reorders an
  interview (ADR 0076 asks its own declared questions), never replaces the
  random audit sample, and never reaches a serving path. Queue membership
  is a suggestion about where a person should look.
  """

  alias AshInduction.Posterior

  @defaults [limit: :infinity]

  @doc """
  Ranks `cases` by how much the posterior's surviving candidates disagree
  on each. `eval_fn` takes `{case, candidate}` and returns
  `{:ok, prediction}` or `{:error, term}`; candidates that error contribute
  their mass to the out-of-model bucket, which shows up as `dummy_share`.

  Returns a list of `%{case:, entropy:, dummy_share:, buckets:}` sorted by
  descending entropy, stable on ties (input order preserved), optionally cut
  to `limit:`. Empty cases give an empty list.
  """
  @spec rank(
          Enum.t(),
          Posterior.t(),
          (term(), term() -> {:ok, term()} | {:error, term()}),
          keyword()
        ) :: [
          map()
        ]
  def rank(cases, posterior, eval_fn, opts \\ []) do
    opts = Keyword.validate!(opts, @defaults)
    limit = opts[:limit]

    cases
    |> Enum.map(fn case_item ->
      per_case = fn candidate -> eval_fn.(case_item, candidate) end
      buckets = Posterior.predict_distribution(posterior, case_item, per_case)

      dummy_share =
        buckets
        |> Enum.filter(& &1.dummy?)
        |> Enum.map(& &1.probability)
        |> Enum.sum()

      %{
        case: case_item,
        entropy: Posterior.disagreement_entropy(buckets),
        dummy_share: dummy_share,
        buckets: buckets
      }
    end)
    |> Enum.sort_by(& &1.entropy, :desc)
    |> then(fn ranked ->
      if is_integer(limit), do: Enum.take(ranked, limit), else: ranked
    end)
  end
end
