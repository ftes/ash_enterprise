defmodule AshEnterprise.Attention.Reading do
  @moduledoc """
  Reads the sources of attention and puts their items in one order
  (`AshEnterprise.Attention`).

  ## Each source on its own

  A source is read as the actor, in the tenant, with authorization on whatever the caller
  asked for. One that returns an error or raises does not fail the list and does not leave it
  short: it becomes an item, `unread:<source>`, blocked and critical, because what was in it
  may have been as bad as anything can be. So does every source for an actor with no tenant,
  which is asked of nothing.

  A source whose door is closed to the actor (`c:AshEnterprise.Attention.Source.admits?/1`)
  is not read and leaves nothing behind.

  ## The bound

  Each source gives `bound/0` items. One more row than that is asked for, so a source that has
  more is known without counting it, and it says so in an item of its own (`more:<source>`),
  which takes the severity, the state and the time of the last item listed: nothing beyond it
  is worse, because the rows come worst first from the database.

  ## The count

  `summary/1` reads the same rows without the titles. The list and the badge are one read, so
  they cannot disagree about what is worst.
  """

  use Ash.Resource.Preparation

  require Logger

  alias AshEnterprise.Attention.{Item, Scale}
  alias AshEnterprise.Attention.Sources.{Findings, Runs, Tasks}

  @sources [Tasks, Runs, Findings]
  @bound 100

  @doc "The most items one source gives."
  @spec bound() :: pos_integer()
  def bound, do: @bound

  @doc "The sources."
  @spec sources() :: [module()]
  def sources, do: @sources

  # The rows are made when the query runs, with the actor it runs as, and given to the
  # `Simple` data layer, which applies whatever filter, sort, limit and offset the query has.
  @impl true
  def prepare(query, opts, _context) do
    Ash.Query.before_action(query, fn query ->
      context = query.context[:private] || %{}
      items = items(opts[:mode], context[:actor], query.tenant, true)
      Ash.DataLayer.Simple.set_data(query, items)
    end)
  end

  @doc "The worst active severity, the number of active items and whether all of it was read."
  @spec summary(map()) :: map()
  def summary(context) do
    items = :all |> items(context.actor, context.tenant, false) |> Enum.filter(&Scale.active?/1)

    %{
      worst: List.first(items) && List.first(items).severity,
      count: Enum.count(items, &(not &1.unread? and not &1.more?)),
      more?: Enum.any?(items, & &1.more?),
      unread?: Enum.any?(items, & &1.unread?),
      read_at: DateTime.utc_now()
    }
  end

  @doc "The items of `mode` for `actor` in `tenant`, in order, with their titles or without."
  @spec items(AshEnterprise.Attention.mode(), term(), term(), boolean()) :: [Item.t()]
  def items(mode, actor, tenant, labelled?) do
    @sources
    |> Enum.filter(&(mode in &1.modes() and &1.admits?(actor)))
    |> Enum.flat_map(&read(&1, mode, actor, tenant, labelled?))
    |> Scale.sort()
    |> Enum.with_index(fn item, position -> %{item | position: position} end)
  end

  # A person in no tenant: every source is some tenant's, so there is nothing to ask and
  # nothing to conclude.
  defp read(source, _mode, actor, nil, _labelled?), do: [unread(source, actor)]

  defp read(source, mode, actor, tenant, labelled?) do
    opts = [actor: actor, tenant: tenant, authorize?: true]

    mode
    |> source.query(opts)
    |> Ash.Query.load(if(labelled?, do: source.labels(), else: []))
    |> Ash.Query.limit(@bound + 1)
    |> Ash.read(opts)
    |> case do
      {:ok, records} ->
        records
        |> Enum.map(&source.item(&1, actor, labelled?))
        |> bounded(source, actor)

      {:error, error} ->
        unread(source, actor, Exception.message(error))
    end
  rescue
    error -> unread(source, actor, Exception.format(:error, error, __STACKTRACE__))
  end

  defp bounded(items, source, actor) do
    case Enum.split(items, @bound) do
      {items, []} ->
        items

      {items, _beyond} ->
        last = items |> Scale.sort() |> List.last()

        more = %Item{
          id: "more:#{source.name()}",
          source: last.source,
          severity: last.severity,
          state: last.state,
          title: source.more_title(@bound),
          href: source.href(actor),
          at: last.at,
          more?: true
        }

        [more | items]
    end
  end

  # What failed is for the operator's log: the reader is told only that it did.
  defp unread(source, actor, problem) do
    Logger.error("Attention: #{source.name()} could not be read: #{problem}")
    [unread(source, actor)]
  end

  defp unread(source, actor) do
    %Item{
      id: "unread:#{source.name()}",
      source: source.name(),
      severity: :critical,
      state: :blocked,
      title: source.unread_title(),
      href: source.href(actor),
      at: DateTime.utc_now(),
      unread?: true
    }
  end
end
