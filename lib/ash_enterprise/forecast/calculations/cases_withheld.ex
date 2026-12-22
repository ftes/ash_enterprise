defmodule AshEnterprise.Forecast.Calculations.CasesWithheld do
  @moduledoc """
  Whether a run holds a case the reader may not read (`AshEnterprise.Forecast.Reader`), so
  that a list of the others is not taken for all of them. It says that there is one, and not
  how many. Nil when the run's stored answer cannot be read.
  """

  use Ash.Resource.Calculation

  require Ash.Query

  alias AshEnterprise.Forecast.{ForecastRun, Reader, StoredAnswer}

  @impl true
  def load(_query, _opts, _context), do: [:id]

  @impl true
  def calculate(records, _opts, context) do
    opts = [
      actor: context.actor,
      tenant: context.tenant,
      authorize?: context.authorize? != false
    ]

    ids = Enum.map(records, & &1.id)

    with {:ok, runs} <- ForecastRun |> Ash.Query.filter(id in ^ids) |> Reader.runs(opts) do
      named =
        for {run, _review} <- runs, {:ok, cases} <- [StoredAnswer.cases(run)], into: %{} do
          {run.id, Enum.map(cases, & &1.instance_id)}
        end

      with {:ok, readable} <- named |> Map.values() |> List.flatten() |> Reader.readable(opts) do
        {:ok,
         Enum.map(ids, fn id ->
           case named do
             %{^id => cases} -> not Enum.all?(cases, &is_map_key(readable, &1))
             _unreadable -> nil
           end
         end)}
      end
    end
  end
end
