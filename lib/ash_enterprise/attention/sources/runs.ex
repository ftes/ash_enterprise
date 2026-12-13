defmodule AshEnterprise.Attention.Sources.Runs do
  @moduledoc """
  Agent runs that stand still until a person does something, as far as the reader may read
  them (`AshEnterprise.Execution.Run`).

  A run waiting for a review has finished its work without anyone, or anything, able to say it
  met its criteria. That is not known, so it is blocked. One waiting on its budget, a limit or
  a person is open. A wait this does not know is blocked, and critical.

  A run a person paused is set aside (`:shelved`): it stands still because they said so, and
  asks for nothing until it is resumed. One whose wait is not known stays blocked: pausing it
  settled nothing.

  A run waiting on its own tool calls is left out: it goes on by itself, and the approval or
  the question a call waits on is an item of `AshEnterprise.Attention.Sources.Tasks`. Runs made
  to measure an agent (`mode` other than `:live`) are left out too: nobody is waiting on them.
  """

  @behaviour AshEnterprise.Attention.Source

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query
  import Ash.Expr

  alias AshEnterprise.Assistant.Lookups.Work
  alias AshEnterprise.Attention.{Item, Scale}
  alias AshEnterprise.Execution.Run
  alias AshEnterprise.Surfaces

  # The waits this can read, and the severity of each.
  @known [:budget, :limit, :human]

  @impl true
  def name, do: :run

  @impl true
  def modes, do: [:unacked, :all, :blocked, :shelved]

  @impl true
  def admits?(_actor), do: true

  @impl true
  def labels, do: []

  @impl true
  def query(mode, opts) do
    Run
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(
      mode == :live and
        ((status == :waiting and (is_nil(blocked_on) or blocked_on != :tools)) or
           (status in [:queued, :running, :waiting] and not is_nil(paused_at)))
    )
    |> in_mode(mode)
    |> Ash.Query.calculate(:attention_rank, :integer, rank())
    |> Ash.Query.sort([
      {calc(^rank(), type: :integer), :asc},
      {:modified_on, :desc},
      {:id, :asc}
    ])
  end

  defp in_mode(query, :blocked), do: Ash.Query.filter(query, ^not_known())

  defp in_mode(query, :shelved),
    do: Ash.Query.filter(query, not is_nil(paused_at) and not (^not_known()))

  defp in_mode(query, :unacked),
    do: Ash.Query.filter(query, is_nil(paused_at) or ^not_known())

  defp in_mode(query, :all), do: query

  # A wait nobody can read. Only a waiting run has one: a paused run that is queued or
  # running waits on nothing but the pause.
  defp not_known do
    expr(status == :waiting and (is_nil(blocked_on) or blocked_on not in ^[:tools | @known]))
  end

  # A run set aside comes after every one that still asks for something.
  defp rank do
    expr(
      cond do
        not is_nil(paused_at) and not (^not_known()) -> 3
        blocked_on in [:budget, :limit, :review] -> 1
        blocked_on == :human -> 2
        true -> 0
      end
    )
  end

  @impl true
  def item(run, actor, labelled?) do
    state = state(run)

    %Item{
      id: "run:#{run.id}",
      source: :run,
      severity: Scale.severity(run.calculations[:attention_rank]),
      state: state,
      title: if(labelled?, do: title(state, run.blocked_on)),
      href: if(labelled?, do: record_href(run, actor)),
      at: if(state == :shelved, do: run.paused_at, else: run.modified_on)
    }
  end

  defp state(run) do
    cond do
      run.status == :waiting and Scale.blocked?(run.blocked_on, [:tools | @known]) -> :blocked
      not is_nil(run.paused_at) -> :shelved
      true -> :open
    end
  end

  defp title(:shelved, _on), do: gettext("An agent run is paused")
  defp title(_state, on), do: title(on)

  defp title(:budget), do: gettext("An agent run has spent its token budget and waits")
  defp title(:limit), do: gettext("An agent run has reached a limit and waits")
  defp title(:human), do: gettext("An agent run waits for a person")

  defp title(:review),
    do: gettext("An agent run waits for a review: whether it met its criteria is not known")

  defp title(_not_known), do: gettext("An agent run waits, and why is not known")

  defp record_href(run, actor) do
    if Surfaces.open?(Surfaces.fetch!(:explorer), actor),
      do: Work.explorer_path("run:#{run.id}")
  end

  @impl true
  def href(actor) do
    surface = Surfaces.fetch!(:explorer)
    if Surfaces.open?(surface, actor), do: surface.path
  end

  @impl true
  def unread_title, do: gettext("Agent runs could not be read. Whether one waits is not known.")

  @impl true
  def more_title(bound),
    do: gettext("More agent runs wait than the %{count} listed.", count: bound)
end
