defmodule AshEnterprise.Induction.NextEvidence do
  @moduledoc """
  Which open case would tell a person most about the candidates (ADR 0096).

  `most_informative/3` asks of each open case: if somebody settled it, how much doubt
  between the candidates would be left? The doubt is the Shannon entropy, in nats, of the
  posterior over the candidates and the out-of-model share, and what a case would leave is
  the mean over the answers it could get, each weighted by the posterior mass of the
  candidates that predict it.

  For an answer, the candidates that predicted another one lose their mass, and the ones that
  predicted it share it. A candidate that predicts nothing for the case (an error, `nil` or
  `:unknown`) keeps the mass it had, and so does the out-of-model share: no answer counts for
  or against what made no prediction. The likelihood that says this is the one that gives a
  silent candidate the same chance of every answer as the ones that spoke.

  It is advice on where to look. It settles nothing, it uses an uncalibrated posterior, and it
  never replaces the random audit sample.
  """

  alias AshInduction.Posterior

  # Sums of the same numbers in another order differ in the last digits, which is no reason
  # to prefer a case.
  @digits 12

  @typedoc "An open case. Ties are broken by the smallest `ref`."
  @type open_case :: %{required(:ref) => String.t(), optional(atom()) => term()}

  @type answer :: %{
          case: open_case(),
          expected_entropy: float(),
          current_entropy: float()
        }

  @typedoc """
  Why there is no such case: none is open, the posterior holds no candidate, or the
  candidates that answer agree on every open case, so that settling one tells none from
  another.
  """
  @type nothing :: :no_open_case | :no_candidate | :no_case_tells_them_apart

  @doc """
  The open case whose answer is expected to leave the least entropy, or why there is none.

  `predict` takes a case and a candidate and returns `{:ok, prediction}` or `{:error, term}`,
  as for `AshEnterprise.Induction.Disagreement.rank/4`.
  """
  @spec most_informative(
          [open_case()],
          Posterior.t(),
          (open_case(), term() -> {:ok, term()} | {:error, term()})
        ) :: {:ok, answer()} | {:none, nothing()}
  def most_informative([], _posterior, _predict), do: {:none, :no_open_case}

  def most_informative(cases, %Posterior{entries: entries}, predict) do
    if Enum.all?(entries, & &1.dummy?) do
      {:none, :no_candidate}
    else
      current = entries |> Enum.map(& &1.probability) |> entropy()

      {expected, _ref, best} =
        cases
        |> Enum.map(&{&1 |> expected_entropy(entries, predict) |> round_off(), &1.ref, &1})
        |> Enum.min_by(fn {expected, ref, _case} -> {expected, ref} end)

      if expected < round_off(current),
        do: {:ok, %{case: best, expected_entropy: expected, current_entropy: round_off(current)}},
        else: {:none, :no_case_tells_them_apart}
    end
  end

  defp expected_entropy(open_case, entries, predict) do
    {silent, spoken} =
      entries
      |> Enum.map(&{prediction(&1, open_case, predict), &1.probability})
      |> Enum.split_with(fn {prediction, _mass} -> prediction == :none end)

    silent = Enum.map(silent, &elem(&1, 1))
    total = spoken |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    if total > 0.0 do
      spoken
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {_answer, masses} -> entropy_after(masses, silent, total) end)
      |> Enum.sum()
    else
      entropy(silent)
    end
  end

  # What one answer would leave, times the chance of it: those that predicted it keep their
  # proportions and take the mass of those that did not.
  defp entropy_after(masses, silent, total) do
    share = Enum.sum(masses) / total

    if share > 0.0,
      do: share * entropy(silent ++ Enum.map(masses, &(&1 / share))),
      else: 0.0
  end

  defp prediction(%{dummy?: true}, _open_case, _predict), do: :none

  defp prediction(%{candidate: candidate}, open_case, predict) do
    case predict.(open_case, candidate) do
      {:ok, silent} when silent in [nil, :unknown] -> :none
      {:ok, prediction} -> {:predicts, prediction}
      {:error, _reason} -> :none
    end
  end

  defp entropy(masses) do
    masses
    |> Enum.reject(&(&1 == 0.0))
    |> Enum.reduce(0.0, fn mass, sum -> sum - mass * :math.log(mass) end)
  end

  defp round_off(value), do: Float.round(value * 1.0, @digits)
end
