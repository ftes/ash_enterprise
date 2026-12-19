# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshEnterprise.Mdm.Blocking do
  @moduledoc """
  The name half of blocking (ADR 0017), shared by the import
  (`AshEnterprise.Mdm.BatchWorker`) and the people sweep
  (`AshEnterprise.Mdm.People.Pipeline`): the people whose name is close
  enough by trigram, **closest first**, cut at 50.

  The order is what the cut keeps. Ordered by name, the cut kept the
  alphabetically first of everyone close enough, so in a large tenant the
  person with the very same name was usually dropped and never compared.
  Ties are broken by id, so a retried job reads the same people.
  """

  require Ash.Query
  import Ash.Expr, only: [calc: 2]

  @limit 50

  @doc "How many people a name shortlists at most."
  @spec limit() :: pos_integer()
  def limit, do: @limit

  @doc "Narrows a query on people to the shortlist for `name`."
  @spec name_shortlist(Ash.Query.t() | module(), String.t()) :: Ash.Query.t()
  def name_shortlist(query, name) when is_binary(name) do
    wanted = String.trim(name)

    query
    |> Ash.Query.filter(fragment("lower(?) % lower(?)", name, ^wanted))
    |> by_similarity(wanted)
    |> Ash.Query.limit(@limit)
  end

  @doc "`query` ordered by how similar each name is to `name`, ties by id."
  @spec by_similarity(Ash.Query.t() | Ash.Resource.t(), String.t()) :: Ash.Query.t()
  def by_similarity(query, name) when is_binary(name) do
    wanted = String.trim(name)

    Ash.Query.sort(query, [
      {calc(fragment("similarity(lower(?), lower(?))", name, ^wanted), type: :float), :desc},
      {:id, :asc}
    ])
  end
end
