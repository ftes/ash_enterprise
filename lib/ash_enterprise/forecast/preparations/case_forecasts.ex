defmodule AshEnterprise.Forecast.Preparations.CaseForecasts do
  @moduledoc """
  The rows of `AshEnterprise.Forecast.CaseForecast`, made when the query runs, with the
  actor it runs as.
  """

  use Ash.Resource.Preparation

  require Ash.Query

  alias Ash.Error.Query.{InvalidArgument, NotFound}
  alias AshEnterprise.Forecast.{CaseForecast, ForecastRun, Reader, StoredAnswer}

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      run_id = Ash.Query.get_argument(query, :run_id)
      actor = get_in(query.context, [:private, :actor])
      opts = [actor: actor, tenant: query.tenant, authorize?: true]

      case rows(run_id, opts) do
        {:ok, rows} -> Ash.DataLayer.Simple.set_data(query, rows)
        {:error, error} -> Ash.Query.add_error(query, error)
      end
    end)
  end

  defp rows(run_id, opts) do
    with {:ok, {run, review}} <- run(run_id, opts),
         {:ok, cases} <- cases(run),
         {:ok, readable} <- cases |> Enum.map(& &1.instance_id) |> Reader.readable(opts) do
      observed = observed(run, review)

      {:ok,
       for %{instance_id: id} = answer <- cases, subject = readable[id] do
         CaseForecast
         |> struct!(answer)
         |> struct!(subject)
         |> struct!(
           id: "#{run.id}:#{id}",
           run_id: run.id,
           observed: observed && Map.get(observed, id, :not_observed)
         )
       end}
    end
  end

  defp run(run_id, opts) do
    case ForecastRun |> Ash.Query.filter(id == ^run_id) |> Reader.runs(opts) do
      {:ok, [run]} ->
        {:ok, run}

      {:ok, []} ->
        {:error, NotFound.exception(primary_key: %{id: run_id}, resource: ForecastRun)}

      {:error, error} ->
        {:error, error}
    end
  end

  defp cases(run) do
    with {:error, :malformed} <- StoredAnswer.cases(run) do
      {:error,
       InvalidArgument.exception(
         field: :run_id,
         message: "names a run whose stored answer cannot be read",
         value: run.id
       )}
    end
  end

  defp observed(_run, nil), do: nil

  defp observed(run, review) do
    case StoredAnswer.observed(run, review) do
      {:ok, observed} -> observed
      {:error, :malformed} -> nil
    end
  end
end
