defmodule AshEnterprise.Forecast.StoredAnswer do
  @moduledoc """
  What an issued run says about each case, read from the run and nothing else (ADR 0098).

  A run stores one JSON document. Every read of a run goes through here, so they agree
  on what it says, and on when it says nothing that can be read. Nothing is worked out
  again: a probability is the one that was stored.

  A document that does not hold together is `{:error, :malformed}` as a whole. A case is
  never dropped from it and never given a zero, because a shorter list would pass for a
  complete one.
  """

  alias AshEnterprise.Forecast.{ForecastReview, ForecastRun}

  @standings [:completed, :errored, :failed, :cancelled, :still_open]
  @observations @standings ++ [:not_observed]

  @typedoc """
  One open case. `settled` counts the past cases of its age by how each stood one horizon
  later, `settled_cases` is their total, and `unknown` ones are in neither. Exactly one of
  `probability` and `abstention` is set.
  """
  @type case_answer :: %{
          instance_id: Ecto.UUID.t(),
          age_days: number(),
          settled: %{atom() => non_neg_integer()},
          settled_cases: non_neg_integer(),
          unknown: non_neg_integer(),
          probability: float() | nil,
          abstention: atom() | nil
        }

  @doc "How a settled case can have stood."
  @spec standings() :: [atom()]
  def standings, do: @standings

  @doc "How a review can say a case stood: a standing, or that nobody could tell."
  @spec observations() :: [atom()]
  def observations, do: @observations

  @doc "Why a run, or one case in it, can have no probability."
  @spec abstentions() :: [atom()]
  def abstentions,
    do: Ash.Resource.Info.attribute(ForecastRun, :abstention).constraints[:one_of]

  @doc "The cases a run answers about. A run that abstained as a whole names none."
  @spec cases(ForecastRun.t()) :: {:ok, [case_answer()]} | {:error, :malformed}
  def cases(%ForecastRun{result: nil, abstention: abstention}) when not is_nil(abstention),
    do: {:ok, []}

  def cases(%ForecastRun{result: %{"per_subject" => [_ | _] = entries}, abstention: nil}),
    do: all(entries, &case_answer/1)

  def cases(%ForecastRun{}), do: {:error, :malformed}

  @doc """
  How a run's review says each case stood, by instance id. A review of another answer
  than the one the run holds, or one that cannot be read, is malformed.
  """
  @spec observed(ForecastRun.t(), ForecastReview.t()) ::
          {:ok, %{Ecto.UUID.t() => atom()}} | {:error, :malformed}
  def observed(%ForecastRun{run_digest: digest}, %ForecastReview{
        run_digest: digest,
        outcomes: %{} = outcomes
      }) do
    with {:ok, pairs} <- all(Map.to_list(outcomes), &partition/1) do
      {:ok, pairs |> List.flatten() |> Map.new()}
    end
  end

  def observed(%ForecastRun{}, %ForecastReview{}), do: {:error, :malformed}

  defp partition({name, ids}) when is_list(ids) do
    with standing when not is_nil(standing) <-
           Enum.find(@observations, &(to_string(&1) == name)),
         {:ok, ids} <- all(ids, &Ecto.UUID.cast/1) do
      {:ok, Enum.map(ids, &{&1, standing})}
    end
  end

  defp partition(_outcome), do: :error

  defp case_answer(
         %{
           "instance_id" => id,
           "age_days" => age,
           "outcomes" => %{} = outcomes,
           "sample_size" => total,
           "unknown" => unknown
         } = entry
       )
       when is_number(age) and age >= 0 and is_integer(unknown) and unknown >= 0 do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, counts} <- all(@standings, &count(outcomes, &1)),
         true <- Enum.sum(counts) == total,
         {:ok, answer} <- answer(entry, total) do
      {:ok,
       Map.merge(answer, %{
         instance_id: id,
         age_days: age,
         settled: @standings |> Enum.zip(counts) |> Map.new(),
         settled_cases: total,
         unknown: unknown
       })}
    end
  end

  defp case_answer(_entry), do: :error

  defp count(outcomes, standing) do
    case Map.get(outcomes, to_string(standing)) do
      count when is_integer(count) and count >= 0 -> {:ok, count}
      _other -> :error
    end
  end

  defp answer(%{"probability" => _, "abstention" => _}, _total), do: :error

  defp answer(%{"probability" => probability}, total)
       when is_number(probability) and probability >= 0 and probability <= 1 and total > 0,
       do: {:ok, %{probability: probability * 1.0, abstention: nil}}

  defp answer(%{"abstention" => name}, _total) do
    case Enum.find(abstentions(), &(to_string(&1) == name)) do
      nil -> :error
      abstention -> {:ok, %{probability: nil, abstention: abstention}}
    end
  end

  defp answer(_entry, _total), do: :error

  # Every item, or none of them.
  defp all(items, fun) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, done} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | done]}}
        _not_readable -> {:halt, {:error, :malformed}}
      end
    end)
    |> case do
      {:ok, done} -> {:ok, Enum.reverse(done)}
      malformed -> malformed
    end
  end
end
