defmodule AshEnterprise.SystemOne.FactLineage.Rows do
  @moduledoc """
  Supplies `AshEnterprise.SystemOne.FactLineage`'s rows to the simple data
  layer: the Why answer for the fact the read is filtered on, as rows.

  The fact is found in the query's filter at read time (a `fact_id ==` filter,
  which the facts surface's context filter is), so the rows are built for that
  one fact and nothing else. An answer that cannot be given is one gap row
  saying so.
  """

  use Ash.Resource.Preparation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Why
  alias AshEnterprise.SystemOne.FactLineage

  @impl true
  def prepare(query, _opts, context) do
    Ash.Query.before_action(query, fn query ->
      rows =
        case Ash.Filter.fetch_simple_equality_predicate(query.filter, :fact_id) do
          {:ok, fact_id} -> rows(fact_id, context.actor, query.tenant || context.tenant)
          :error -> []
        end

      Ash.DataLayer.Simple.set_data(query, rows)
    end)
  end

  defp rows(fact_id, actor, tenant) do
    fact_id
    |> answer(actor, tenant)
    |> Enum.with_index(fn row, position ->
      struct!(
        FactLineage,
        row
        |> Map.take([:kind, :what, :summary, :plan, :by, :at, :from])
        |> Map.merge(%{id: "#{fact_id}/#{position}", fact_id: fact_id, position: position})
      )
    end)
  end

  defp answer(fact_id, actor, tenant) do
    address = "#{Provenance.base()}/fact/#{fact_id}#value"

    case Provenance.explain(address, actor: actor, tenant: tenant) do
      {:ok, %{explanation: explanation, correlation_ids: correlation_ids}} ->
        Why.rows(explanation, correlation_ids)

      {:error, _error} ->
        [
          %{
            kind: :gap,
            what: dgettext("provenance", "could not be read"),
            summary: dgettext("provenance", "Where this fact came from could not be read.")
          }
        ]
    end
  end
end
