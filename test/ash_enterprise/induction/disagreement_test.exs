defmodule AshEnterprise.Induction.DisagreementTest do
  @moduledoc """
  The disagreement queue is pure advisory ordering: highest entropy first,
  stable on ties, erroring candidates land in the out-of-model share, and
  the shape never hides a case.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Induction.Disagreement
  alias AshInduction.Posterior

  # Two live candidates with near-equal scores; their predictions differ.
  @posterior Posterior.compute([
               %{score: 0.9, candidate: :a, key: :a},
               %{score: 1.0, candidate: :b, key: :b}
             ])

  test "cases where candidates disagree rank above agreement" do
    eval = fn
      :agreed, _candidate -> {:ok, "same"}
      :disputed, %{candidate: :a} -> {:ok, "x"}
      :disputed, %{candidate: :b} -> {:ok, "y"}
    end

    ranked = Disagreement.rank([:agreed, :disputed], @posterior, eval)

    assert Enum.map(ranked, & &1.case) == [:disputed, :agreed]
    assert hd(ranked).entropy > 0.0
    # Degenerate distribution: log-sum-exp leaves float dust, never a spread.
    assert List.last(ranked).entropy < 1.0e-12
  end

  test "ties keep input order and limit cuts the tail" do
    eval = fn _case, %{candidate: candidate} -> {:ok, to_string(candidate)} end

    ranked = Disagreement.rank([:one, :two, :three], @posterior, eval, limit: 2)

    assert Enum.map(ranked, & &1.case) == [:one, :two]
  end

  test "an erroring candidate routes its mass to the dummy share" do
    eval = fn
      _case, %{candidate: :a} -> {:ok, "x"}
      _case, %{candidate: :b} -> {:error, :instrument_down}
    end

    [%{dummy_share: share, entropy: entropy}] =
      Disagreement.rank([:only], @posterior, eval)

    assert share > 0.0
    # One real prediction plus out-of-model mass: still disagreement.
    assert entropy > 0.0
  end

  test "empty cases give an empty queue" do
    assert Disagreement.rank([], @posterior, fn _c, _x -> {:ok, "x"} end) == []
  end
end
