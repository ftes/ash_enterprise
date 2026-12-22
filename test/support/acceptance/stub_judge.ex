defmodule AshEnterprise.Test.Acceptance.StubJudge do
  @moduledoc """
  A judge for tests of the certify compile (`AshAcceptance.Judge`): every component,
  answering from its options, and telling the test process (`pid:`) each call it took,
  so a test can show what was, and was not, called.

    * `fail: {call, {reason, detail}}` makes `call` (`:identity`, `:embed`, `:rerank`,
      `:decide`, `:verdict`) answer that error;
    * `wrong_canary: true` makes the verdicter answer `contradicts` to everything, the
      canary included;
    * otherwise every decision is `supports` at 0.9, and every verdict `supports`, citing
      the first atom of its shortlist.

  It sends nothing anywhere. `config/1` builds a whole judge configuration of it.
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Embedder
  @behaviour AshAcceptance.Judge.Reranker
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  @impl AshAcceptance.Judge.Component
  def configure(opts), do: {:ok, Map.new(opts)}

  @impl AshAcceptance.Judge.Component
  def identity(conf) do
    with :ok <- called(conf, :identity),
         do: {:ok, %{"model" => "stub", "digest" => nil, "runtime" => "stub"}}
  end

  @impl AshAcceptance.Judge.Embedder
  def embed(conf, texts, _type) do
    with :ok <- called(conf, :embed), do: {:ok, Enum.map(texts, &vector/1)}
  end

  # A bag of letters: enough to rank by overlap, and deterministic.
  defp vector(text) do
    counts = text |> String.downcase() |> String.to_charlist() |> Enum.frequencies()
    Enum.map(?a..?z, &((counts[&1] || 0) + 0.01))
  end

  @impl AshAcceptance.Judge.Reranker
  def rerank(conf, query, documents, top_k) do
    with :ok <- called(conf, :rerank) do
      words = words(query)

      {:ok,
       documents
       |> Enum.with_index()
       |> Enum.map(fn {d, i} ->
         %{index: i, score: MapSet.size(MapSet.intersection(words, words(d)))}
       end)
       |> Enum.sort_by(&{-&1.score, &1.index})
       |> Enum.take(top_k)}
    end
  end

  defp words(text),
    do: ~r/\w+/u |> Regex.scan(String.downcase(text)) |> List.flatten() |> MapSet.new()

  @impl AshAcceptance.Judge.Decider
  def decide(conf, _request, candidates) do
    with :ok <- called(conf, :decide) do
      {:ok,
       Enum.map(candidates, fn _candidate ->
         %{
           answer: "supports",
           probabilities: %{"supports" => 0.9, "contradicts" => 0.05, "irrelevant" => 0.05}
         }
       end)}
    end
  end

  @impl AshAcceptance.Judge.Verdicter
  def verdict(conf, request) do
    with :ok <- called(conf, :verdict) do
      [first | _] = request["shortlist"]

      if conf[:wrong_canary],
        do: {:ok, %{verdict: "contradicts", reason: "it says otherwise", cited_ids: [first.id]}},
        else:
          {:ok, %{verdict: "supports", reason: "the shortlist shows it", cited_ids: [first.id]}}
    end
  end

  defp called(conf, call) do
    if pid = conf[:pid], do: send(pid, {:judge_called, conf[:name], call})

    case conf[:fail] do
      {^call, {reason, detail}} -> {:error, {reason, detail}}
      _ -> :ok
    end
  end

  @doc "A judge configuration of stubs; `opts` go to every component (`name:` is set per component)."
  def config(opts \\ []) do
    for name <- [:embedder, :reranker, :decider, :verdicter],
        do: {name, {__MODULE__, Keyword.put(opts, :name, name)}}
  end
end
