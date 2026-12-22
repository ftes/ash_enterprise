defmodule AshEnterprise.Forecast.Claim do
  @moduledoc """
  A percentage on a forecast interval is earned, never printed (ADR 0098
  Decision 4; plan §4): "if the range hasn't earned a coverage claim, don't
  label it 80%."

  `assess/2` takes the coverage results of reviewed runs — one boolean per
  run, whether the observed rate fell inside the nominal interval on that
  run's rate (`AshEnterprise.Forecast.Backtest` measures it) —
  and decides whether the nominal level may be attached. Below the minimum
  number of reviews it refuses; when the observed coverage is materially
  below nominal it refuses; only a load-bearing sample earns the label.

  The nominal level is a *claim about the interval's behaviour*, not a
  probability that any particular outcome happens. Nothing here reads a
  serving path.
  """

  @nominal 0.95
  @minimum_runs 20
  @tolerance 0.10

  @doc "The nominal level every interval carries until it is earned."
  @spec nominal() :: float()
  def nominal, do: @nominal

  @doc "How many reviewed runs it takes before the level can be assessed at all."
  @spec minimum_runs() :: pos_integer()
  def minimum_runs, do: @minimum_runs

  @doc """
  Assesses whether the nominal level is earned on `results` (a list of
  booleans, one per reviewed run).

  Returns `%{nominal:, n:, observed_coverage:, earned?:, reason:}` where
  `reason` is `nil` when earned, or `:n_below_minimum` /
  `:coverage_below_nominal`. `observed_coverage` is `nil` below the
  minimum sample — an unmeasured rate is not a measured zero.
  """
  @spec assess([boolean()], float()) :: %{
          nominal: float(),
          n: non_neg_integer(),
          observed_coverage: float() | nil,
          earned?: boolean(),
          reason: atom() | nil
        }
  def assess(results, nominal \\ @nominal) when is_list(results) do
    n = length(results)
    covered = Enum.count(results, & &1)

    if n < @minimum_runs do
      %{
        nominal: nominal,
        n: n,
        observed_coverage: nil,
        earned?: false,
        reason: :n_below_minimum
      }
    else
      observed = covered / n

      if observed >= nominal - @tolerance do
        %{
          nominal: nominal,
          n: n,
          observed_coverage: observed,
          earned?: true,
          reason: nil
        }
      else
        %{
          nominal: nominal,
          n: n,
          observed_coverage: observed,
          earned?: false,
          reason: :coverage_below_nominal
        }
      end
    end
  end

  @doc """
  The label to print: `"95%"` only when the level was earned, `nil`
  otherwise. Callers that ignore this get no percentage at all, which is
  the intended failure mode.
  """
  @spec label(map()) :: String.t() | nil
  def label(%{earned?: true, nominal: nominal}), do: "#{round(nominal * 100)}%"
  def label(_assessment), do: nil
end
