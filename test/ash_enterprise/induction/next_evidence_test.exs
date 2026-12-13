defmodule AshEnterprise.Induction.NextEvidenceTest do
  @moduledoc """
  The arithmetic of `AshEnterprise.Induction.NextEvidence`: against an oracle that works out
  every answer's posterior by Bayes' rule over the whole table, and against the identity
  that what a case is expected to settle is the entropy of its answers.
  """

  use ExUnit.Case, async: true

  use ExUnitProperties

  alias AshEnterprise.Induction.NextEvidence
  alias AshInduction.Posterior

  defp posterior(scores) do
    scores
    |> Enum.with_index()
    |> Enum.sort()
    |> Enum.map(fn {score, name} -> %{score: score, key: name} end)
    |> Posterior.compute(dummy_score: 3.0)
  end

  # A case's `answers` holds each candidate's answer by its name.
  defp predict(open_case, %{key: name}), do: Enum.at(open_case.answers, name)

  defp ask(cases, scores), do: NextEvidence.most_informative(cases, posterior(scores), &predict/2)

  defp silent?(answer), do: answer in [{:ok, nil}, {:ok, :unknown}] or match?({:error, _}, answer)

  # -- the oracle: the joint table of candidates by answers, and Bayes' rule on each column

  defp brute_force(open_case, %{entries: entries}) do
    rows =
      for entry <- entries do
        answer = if entry.dummy?, do: {:error, :dummy}, else: predict(open_case, entry.candidate)
        {entry.probability, answer}
      end

    spoken = Enum.reject(rows, fn {_prior, answer} -> silent?(answer) end)
    total = spoken |> Enum.map(&elem(&1, 0)) |> Enum.sum()
    outcomes = spoken |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    if outcomes == [] do
      shannon(Enum.map(rows, &elem(&1, 0)))
    else
      outcomes |> Enum.map(&remaining(&1, rows, spoken, total)) |> Enum.sum()
    end
  end

  defp remaining(outcome, rows, spoken, total) do
    chance = Enum.sum(for {prior, ^outcome} <- spoken, do: prior) / total
    joint = for {prior, answer} <- rows, do: prior * likelihood(answer, outcome, chance)
    evidence = Enum.sum(joint)
    evidence * shannon(Enum.map(joint, &(&1 / evidence)))
  end

  # How likely `outcome` is if the candidate that gave `answer` is right.
  defp likelihood(answer, outcome, chance) do
    cond do
      silent?(answer) -> chance
      answer == outcome -> 1.0
      true -> 0.0
    end
  end

  defp shannon(masses) do
    -(masses |> Enum.filter(&(&1 > 0)) |> Enum.map(&(&1 * :math.log(&1))) |> Enum.sum())
  end

  defp space do
    gen all(
          candidates <- integer(1..5),
          scores <- list_of(float(min: 0.0, max: 6.0), length: candidates),
          tables <-
            list_of(
              list_of(
                member_of([
                  {:ok, "a"},
                  {:ok, "b"},
                  {:ok, "c"},
                  {:ok, nil},
                  {:ok, :unknown},
                  {:error, :no}
                ]),
                length: candidates
              ),
              min_length: 1,
              max_length: 5
            )
        ) do
      cases =
        for {answers, n} <- Enum.with_index(tables), do: %{ref: "case-#{n}", answers: answers}

      {cases, scores}
    end
  end

  property "agrees with the oracle on small spaces" do
    check all({cases, scores} <- space(), max_runs: 300) do
      posterior = posterior(scores)
      current = posterior.entries |> Enum.map(& &1.probability) |> shannon()
      expected = Map.new(cases, &{&1.ref, brute_force(&1, posterior)})
      least = expected |> Map.values() |> Enum.min()

      case ask(cases, scores) do
        {:ok, found} ->
          assert_in_delta found.expected_entropy, least, 1.0e-9
          assert_in_delta expected[found.case.ref], least, 1.0e-9
          assert_in_delta found.current_entropy, current, 1.0e-9
          assert found.expected_entropy < found.current_entropy

        {:none, :no_case_tells_them_apart} ->
          assert_in_delta least, current, 1.0e-9
      end
    end
  end

  property "a case settles the entropy of its answers, and never less than none" do
    check all({[only | _], scores} <- space(), max_runs: 300) do
      with {:ok, found} <- ask([only], scores) do
        groups =
          posterior(scores).entries
          |> Enum.reject(&(&1.dummy? or silent?(predict(only, &1.candidate))))
          |> Enum.group_by(&predict(only, &1.candidate), & &1.probability)
          |> Map.values()
          |> Enum.map(&Enum.sum/1)

        total = Enum.sum(groups)
        settled = total * shannon(Enum.map(groups, &(&1 / total)))
        assert_in_delta found.current_entropy - found.expected_entropy, settled, 1.0e-9
      end
    end
  end

  property "the order of the cases changes nothing" do
    check all({cases, scores} <- space(), seed <- integer(), max_runs: 200) do
      shuffled = Enum.sort_by(cases, &:erlang.phash2({seed, &1.ref}))
      assert ask(cases, scores) == ask(shuffled, scores)
    end
  end

  test "equal cases are decided by the smallest reference" do
    split = [{:ok, "a"}, {:ok, "b"}]
    cases = for ref <- ["m", "b", "z"], do: %{ref: ref, answers: split}
    assert {:ok, %{case: %{ref: "b"}}} = ask(cases, [1.0, 1.0])
  end

  test "the case that splits the mass evenly is preferred" do
    even = %{ref: "z", answers: [{:ok, "a"}, {:ok, "a"}, {:ok, "b"}, {:ok, "b"}]}
    uneven = %{ref: "a", answers: [{:ok, "a"}, {:ok, "a"}, {:ok, "a"}, {:ok, "b"}]}
    assert {:ok, %{case: %{ref: "z"}}} = ask([uneven, even], [1.0, 1.0, 1.0, 1.0])
  end

  test "silence is no evidence: it neither splits the candidates nor shifts their mass" do
    for silence <- [{:ok, nil}, {:ok, :unknown}, {:error, :crashed}] do
      one_spoke = %{ref: "a", answers: [{:ok, "a"}, silence]}
      assert ask([one_spoke], [1.0, 1.0]) == {:none, :no_case_tells_them_apart}
    end
  end

  test "says why there is none" do
    agreed = %{ref: "a", answers: [{:ok, "a"}, {:ok, "a"}]}
    assert ask([], [1.0, 1.0]) == {:none, :no_open_case}
    assert ask([agreed], []) == {:none, :no_candidate}
    assert ask([agreed], [1.0, 1.0]) == {:none, :no_case_tells_them_apart}
  end
end
