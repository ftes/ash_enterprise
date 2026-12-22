defmodule AshEnterprise.Mdm.Audit do
  @moduledoc """
  The random audit of the match band table (ADR 0041, AST-204).

  People only see the pairs the table sends to review, so nobody would ever learn
  how often its admit band merges two different records, or its omit band keeps
  one record apart from itself. So a declared share of the pairs the table would
  merge, and of those it would keep apart, goes to a steward instead, drawn at
  random:

    * **The draw is by the candidate's id alone**
      (`AshJudgments.Calibration.Splits.audit?/3`), never by its score or
      anything about the records, so the pairs checked are a uniform sample of
      what the band decided. A retried job draws the same pairs.
    * **The pair waits in the steward queue** like any review pair, with
      `audit_of` naming the band the table gave. Nothing is merged, or created,
      until the steward decides it: a confirm merges, a reject keeps the records
      apart.
    * **The steward does not see the score**, and no model is asked for a second
      opinion on the pair: they decide it on the records alone.
    * **Their verdict is on the `:audit_sample` basis**, which feeds calibration
      like a review verdict, and the learning source counts it like any decided
      pair (ADR 0047: what is fit on verdicts includes the random audit).

  `findings/2` counts what the checked pairs showed, per rule set, with the
  interval a reader needs before believing a small count.

  The share is declared here, per band, out of 10,000: 500 (5%) of the pairs the
  table would merge, and 100 (1%) of those it would keep apart, which are many
  more. It is a sampling rate, not a threshold: it decides how much stewards
  check, never what happens to a pair once checked.
  """

  require Ash.Query

  alias AshEnterprise.Mdm.MatchCandidate
  alias AshJudgments.Calibration.Splits

  @salt "ash_enterprise.mdm.audit.v1"
  @per_10_000 [admit: 500, omit: 100]

  @doc """
  The share of each band's pairs a steward checks, out of 10,000. A deployment
  may change it with `config :ash_enterprise, #{inspect(__MODULE__)}, per_10_000: [...]`.
  """
  @spec per_10_000(:admit | :omit) :: 0..10_000
  def per_10_000(band) when band in [:admit, :omit] do
    :ash_enterprise
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:per_10_000, [])
    |> Keyword.get(band, @per_10_000[band])
  end

  @doc "Whether a steward checks this pair instead of letting `band` decide it."
  @spec draw?(Ash.Resource.record(), atom()) :: boolean()
  def draw?(%{id: id}, band) when band in [:admit, :omit] and is_binary(id),
    do: Splits.audit?(id, per_10_000(band), salt: @salt)

  def draw?(_candidate, _band), do: false

  @doc """
  What the checked pairs scored by rules with this content hash showed, per band:
  how many a steward decided, how many the band had wrong (a merge of two
  different records, or two records of one kept apart), how many still wait, and
  a 95% Wilson interval on the share wrong.
  """
  @spec findings(String.t() | nil, term()) :: %{
          admit: map(),
          omit: map()
        }
  def findings(nil, _tenant), do: %{admit: empty(), omit: empty()}

  def findings(hash, tenant) do
    rows =
      MatchCandidate
      # Pairs checking a blocking key wait as audited pairs do, but were not
      # drawn from a band's decisions (`AshEnterprise.Mdm.ShadowKeys`).
      |> Ash.Query.filter(rule_set_hash == ^hash and not is_nil(audit_of) and is_nil(shadow_keys))
      |> Ash.Query.select([:audit_of, :status])
      |> Ash.read!(tenant: tenant, authorize?: false)

    %{admit: tally(rows, :admit, :rejected), omit: tally(rows, :omit, :confirmed)}
  end

  defp tally(rows, band, wrong_status) do
    rows = Enum.filter(rows, &(&1.audit_of == band))
    decided = Enum.count(rows, &(&1.status in [:confirmed, :rejected]))
    wrong = Enum.count(rows, &(&1.status == wrong_status))
    waiting = Enum.count(rows, &(&1.status == :pending))
    {low, high} = wilson(wrong, decided)

    %{decided: decided, wrong: wrong, waiting: waiting, low: low, high: high}
  end

  defp empty, do: %{decided: 0, wrong: 0, waiting: 0, low: nil, high: nil}

  @z 1.959963984540054

  @doc "The 95% Wilson score interval for `k` of `n`, or `{nil, nil}` with nothing decided."
  @spec wilson(non_neg_integer(), non_neg_integer()) :: {float() | nil, float() | nil}
  def wilson(_k, 0), do: {nil, nil}

  def wilson(k, n) do
    p = k / n
    z2 = @z * @z
    centre = (p + z2 / (2 * n)) / (1 + z2 / n)
    half = @z * :math.sqrt(p * (1 - p) / n + z2 / (4 * n * n)) / (1 + z2 / n)
    {max(centre - half, 0.0), min(centre + half, 1.0)}
  end
end
