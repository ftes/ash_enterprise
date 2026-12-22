defmodule AshEnterprise.Test.Execution.JudgeWire do
  @moduledoc """
  Stands in for the model behind `AshJudgments.Acceptance` (its `req_llm:` option) in
  the mission judge's tests: a decision is always `supports`; a verdict is `supports`,
  citing the shortlist's first atom. With `put(:down)` every call fails, as an
  unreachable instrument does. Nothing reaches a network.

  The judge calls each stage in a task of its own, so the switch is the application
  environment, not the test's process.
  """

  @key :mission_judge_test_wire

  @doc "Sets the wire `:up` (the default) or `:down`."
  def put(state) when state in [:up, :down],
    do: Application.put_env(:ash_enterprise, @key, state)

  @doc "Back to the default."
  def reset, do: Application.delete_env(:ash_enterprise, @key)

  def evaluate(_model, state, questions, _opts) do
    case Application.get_env(:ash_enterprise, @key, :up) do
      :down -> {:error, "SYNTHETIC: the instrument is unreachable"}
      :up -> {:ok, %{object: Map.new(questions, fn {key, _q} -> {key, answer(state)} end)}}
    end
  end

  defp answer(%{"shortlist" => [%{"id" => first} | _]}),
    do: %{
      "choice" => "supports",
      "probabilities" => %{"supports" => 1.0},
      "confidence" => 1.0,
      "source_ids" => [first]
    }

  defp answer(_decision),
    do: %{
      "choice" => "supports",
      "probabilities" => %{"supports" => 0.9, "contradicts" => 0.05, "irrelevant" => 0.05},
      "confidence" => 0.9
    }
end
