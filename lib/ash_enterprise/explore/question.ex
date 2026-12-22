defmodule AshEnterprise.Explore.Question do
  @moduledoc """
  What a reader asked of a type: the `?q[...]` of an address, without the page number.

  It is data from a browser until somebody asks it. Whoever asks, the library's own parser
  holds it to the page composed for them (`AshA2ui.QueryRunner.parse/2`): a name that page
  does not offer is refused, so a question is worth what its reader may ask and no more.
  """

  alias AshA2ui.{QueryRunner, ResolvedView}
  alias AshEnterprise.Security.ActorContext

  # A condition decides what is found; the order does not.
  @conditions ~w(search filters ranges)
  @keys ["sort" | @conditions]
  @bound 200
  @max_bytes 4_000

  @type t :: %{optional(String.t()) => term()}

  @doc "The most records a static set keeps."
  @spec bound() :: pos_integer()
  def bound, do: @bound

  @doc "The question in an address's `q`: only what a question holds, and nothing blank."
  @spec new(term()) :: t()
  def new(%{} = q), do: q |> Map.take(@keys) |> compact()
  def new(_none), do: %{}

  @doc "Whether it is short enough to keep."
  @spec keepable?(t()) :: boolean()
  def keepable?(question), do: byte_size(Jason.encode!(question)) <= @max_bytes

  @doc """
  The columns it filters and ranges by, as the address names them. A page draws only a few
  pickers, so it is told which of them a question needs.
  """
  @spec asked(t()) :: [String.t()]
  def asked(question) do
    for key <- ~w(filters ranges),
        %{} = named <- [question[key]],
        name <- Map.keys(named),
        do: name
  end

  @doc """
  The question as the reader of `surface` may ask it. One that has a condition they may not
  set is refused whole: asked in part it would find more than it means. An order they may
  not ask for is left out, since it changes nothing that is found.
  """
  @spec ask(map(), t()) :: {:ok, t()} | :error
  def ask(surface, question) do
    case Enum.find(
           [question, Map.delete(question, "sort")],
           &match?({:ok, _}, parse(surface, &1))
         ) do
      nil -> :error
      askable -> {:ok, askable}
    end
  end

  @doc "The ids it finds as `actor`, or `:too_many` past `bound`."
  @spec ids(map(), t(), term(), pos_integer()) :: {:ok, [String.t()]} | :too_many | :error
  def ids(surface, question, actor, bound \\ @bound) do
    table = table(surface)

    with {:ok, params} <- QueryRunner.parse(table, %{"query" => question}),
         opts = [actor: actor, tenant: ActorContext.tenant(actor)],
         {:ok, records, state} <-
           QueryRunner.run(table, %{params | page: 1, page_size: bound}, opts) do
      if state["hasMore"], do: :too_many, else: {:ok, Enum.map(records, & &1.id)}
    else
      _refused -> :error
    end
  end

  defp parse(surface, question),
    do: surface |> table() |> QueryRunner.parse(%{"query" => question})

  defp table(surface) do
    surface |> ResolvedView.resolve() |> Map.fetch!(:tables) |> Enum.find(&(&1.name == :table))
  end

  defp compact(map) do
    for {key, value} <- map,
        is_binary(key),
        value = if(is_map(value), do: compact(value), else: value),
        value not in [nil, "", [], %{}],
        into: %{},
        do: {key, value}
  end
end
