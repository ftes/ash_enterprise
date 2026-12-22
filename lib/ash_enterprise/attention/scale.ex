defmodule AshEnterprise.Attention.Scale do
  @moduledoc """
  The one list of severities, the states, and the order items come in (ADR 0092).

  A severity is `:critical`, `:warning` or `:caution`, and its rank (0 the worst) is what the
  sources sort by in the database, so a bounded read keeps the worst. Severity says how soon
  someone should look. It says nothing about evidence, and no surface may draw it as if it
  did.
  """

  alias AshEnterprise.Attention.Item

  @severities [:critical, :warning, :caution]
  @states [:open, :acknowledged, :resolved, :shelved, :blocked]

  @type severity :: :critical | :warning | :caution
  @type state :: :open | :acknowledged | :resolved | :shelved | :blocked

  # The order of states inside one severity: what someone must still act on, then what
  # someone has taken, then what was set aside, then what is over.
  @state_rank %{open: 0, blocked: 0, acknowledged: 1, shelved: 2, resolved: 3}

  # States that mean "not known", in any source's words.
  @unknown_like ~w(unknown error insufficient review unreachable not_replayed outcome_unknown)a

  @doc "The severities, worst first."
  @spec severities() :: [severity()]
  def severities, do: @severities

  @doc "The states."
  @spec states() :: [state()]
  def states, do: @states

  @doc """
  The severity of a rank. A rank that is missing or out of range is `:critical`: an item is
  never shown as less than it might be.
  """
  @spec severity(term()) :: severity()
  def severity(1), do: :warning
  def severity(rank) when is_integer(rank) and rank >= 2, do: :caution
  def severity(_worst_or_not_known), do: :critical

  @doc "The rank of a severity, 0 the worst."
  @spec rank(severity()) :: 0..2
  def rank(severity), do: Enum.find_index(@severities, &(&1 == severity))

  @doc """
  Whether a source's own word for a state means "not known".

  `known` lists the words the source does know how to read. Any other word is unknown too:
  a state added to a source later is blocked until someone says what it means.
  """
  @spec blocked?(term(), [term()]) :: boolean()
  def blocked?(word, known \\ []), do: word in @unknown_like or word not in known

  @doc "Sorts items: severity, active before resolved, unacknowledged first, newest, then id."
  @spec sort([Item.t()]) :: [Item.t()]
  def sort(items), do: Enum.sort_by(items, &key/1)

  defp key(item),
    do: {rank(item.severity), Map.fetch!(@state_rank, item.state), -moment(item.at), item.id}

  # An item with no time sorts as the newest: not knowing when is no reason to put it last.
  defp moment(nil), do: 9_999_999_999_999_999
  defp moment(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)

  @doc "Whether an item still asks for something: it is neither resolved nor shelved."
  @spec active?(Item.t()) :: boolean()
  def active?(%{state: state}), do: state in [:open, :acknowledged, :blocked]
end
