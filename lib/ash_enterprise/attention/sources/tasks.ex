defmodule AshEnterprise.Attention.Sources.Tasks do
  @moduledoc """
  The process tasks that wait on the reader (`HumanTask.awaiting_me`, the engine's own answer
  to who may act): approvals, questions, outcomes nobody could tell, and every other step a
  person does.

  An outcome nobody could tell (`AshEnterprise.Execution.Resolution`) is critical and blocked
  for as long as it waits: the outside effect may or may not have happened, and someone having
  claimed the task does not say which. An approval is a warning, because someone else's work
  stands still on it; the rest are cautions. A task past its due date is one step worse.
  """

  @behaviour AshEnterprise.Attention.Source

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query
  import Ash.Expr

  alias AshEnterprise.Attention.{Item, Scale}
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution.{Approval, HumanInput, InfoRequest, Resolution}
  alias AshEnterprise.Surfaces

  @approval Approval.key()
  @info InfoRequest.key()
  @question HumanInput.key()
  @resolution Resolution.key()

  @impl true
  def name, do: :task

  @impl true
  def modes, do: [:unacked, :all, :blocked]

  # The candidacy read answers for anyone, and answers nothing to someone no task waits on.
  @impl true
  def admits?(_actor), do: true

  @impl true
  def labels, do: [:subject_label]

  @impl true
  def query(mode, opts) do
    HumanTask
    |> Ash.Query.for_read(:awaiting_me, %{}, opts)
    |> Ash.Query.unset(:sort)
    |> in_mode(mode)
    |> Ash.Query.calculate(:attention_rank, :integer, rank())
    |> Ash.Query.sort([
      {calc(^rank(), type: :integer), :asc},
      {calc(if(status == :claimed and node_id != ^@resolution, do: 1, else: 0), type: :integer),
       :asc},
      {:inserted_at, :desc},
      {:id, :asc}
    ])
  end

  defp in_mode(query, :all), do: query
  defp in_mode(query, :blocked), do: Ash.Query.filter(query, node_id == ^@resolution)

  defp in_mode(query, :unacked),
    do: Ash.Query.filter(query, status == :open or node_id == ^@resolution)

  # 0 critical, 1 warning, 2 caution.
  defp rank do
    expr(
      cond do
        node_id == ^@resolution -> 0
        node_id == ^@approval and due_at < now() -> 0
        node_id == ^@approval -> 1
        due_at < now() -> 1
        true -> 2
      end
    )
  end

  @impl true
  def item(task, actor, labelled?) do
    source = source(task)

    %Item{
      id: "#{source}:#{task.id}",
      source: source,
      severity: Scale.severity(task.calculations[:attention_rank]),
      state: state(source, task.status),
      title: if(labelled?, do: title(task)),
      href: if(labelled?, do: record_href(task, actor)),
      at: task.inserted_at
    }
  end

  defp source(%{node_id: @approval, instance_id: nil}), do: :approval
  defp source(%{node_id: @info, instance_id: nil}), do: :info_request
  defp source(%{node_id: @question, instance_id: nil}), do: :question
  defp source(%{node_id: @resolution}), do: :resolution
  defp source(_task), do: :task

  defp state(:resolution, _status), do: :blocked
  defp state(_source, :open), do: :open
  defp state(_source, :claimed), do: :acknowledged
  defp state(_source, _not_known), do: :blocked

  defp title(task) do
    [task.name, task.subject_label]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.join(" · ")
  end

  defp record_href(%{node_id: @resolution}, actor), do: path(:recovery, actor)

  defp record_href(task, actor) do
    surface = Surfaces.record_surface(HumanTask, task)
    if surface && Surfaces.open?(surface, actor), do: "/app/r/#{surface.key}/#{task.id}"
  end

  defp path(key, actor) do
    surface = Surfaces.fetch!(key)
    if Surfaces.open?(surface, actor), do: surface.path
  end

  @impl true
  def href(actor), do: path(:tasks, actor)

  @impl true
  def unread_title,
    do: gettext("Your tasks and approvals could not be read. What waits there is not known.")

  @impl true
  def more_title(bound),
    do: gettext("More tasks wait on you than the %{count} listed.", count: bound)
end
