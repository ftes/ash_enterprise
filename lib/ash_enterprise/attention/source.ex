defmodule AshEnterprise.Attention.Source do
  @moduledoc """
  One place attention comes from, read as the person asking.

  `c:query/2` is the whole question, and it is put to the database whole: which records the
  mode holds, their rank, their state's rank and their time, worst first, in the order
  `AshEnterprise.Attention.Scale.sort/1` gives the list. That is what lets
  `AshEnterprise.Attention.Reading` ask for a bounded number of rows and know the worst are
  among them.
  """

  alias AshEnterprise.Attention
  alias AshEnterprise.Attention.Item

  @doc "The source's name, as an unread or cut source is listed under it."
  @callback name() :: atom()

  @doc "The modes in which the source can have an item."
  @callback modes() :: [Attention.mode()]

  @doc """
  Whether the reader may be told anything from this source, its absence included.
  `false` is silence: the source is not read, and nothing says it exists.
  """
  @callback admits?(actor :: term()) :: boolean()

  @doc "The records of `mode`, as a query read with `opts` (actor, tenant, `authorize?: true`)."
  @callback query(Attention.mode(), opts :: keyword()) :: Ash.Query.t()

  @doc "What to load to title a record, which a count of them does not need."
  @callback labels() :: [atom()]

  @doc "The item of one record. `labelled?` says whether `c:labels/0` was loaded."
  @callback item(record :: struct(), actor :: term(), labelled? :: boolean()) :: Item.t()

  @doc "Words for a source that could not be read."
  @callback unread_title() :: String.t()

  @doc "Words for what a source had beyond `bound` items."
  @callback more_title(bound :: pos_integer()) :: String.t()

  @doc "The page that shows every record of the source, or nil when the reader may open none."
  @callback href(actor :: term()) :: String.t() | nil
end
