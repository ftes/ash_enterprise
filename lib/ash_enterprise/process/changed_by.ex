defmodule AshEnterprise.Process.ChangedBy do
  @moduledoc """
  Who made the change that started an instance, as its audit event records the actor.

  A recipe starts an instance from an audited write (`AshEnterprise.Audit.EventSource`), and
  the dispatch that started it names that event. The event records who acted, whatever the
  record it wrote: the person (`user_id`), the operator acting as them (`impersonator_id`),
  and the person an automation principal acted for (`on_behalf_of_id`). So the answer does
  not depend on the subject having a field that names a person: a team, a team's role or a
  role's privilege is answered the same way as a person's role.

  `people/1` answers:

    * `{:ok, ids}` - the people the event names; `{:ok, []}` when it names a system actor
      or an automation principal and no person, because then no person made the change;
    * `:unknown` - no dispatch started the instance, its event is in neither log, or the
      event names no actor at all. A review that must not go to the person who made the
      change cannot be offered to anyone then (`AshEnterprise.Process.AssignmentResolver`'s
      `"changed_by"` exclusion).

  Read once per task, in the engine's job, as the platform's process actor; never in a
  policy check.
  """

  alias AshEnterprise.Audit.{ArchivedEvent, EventLog}
  alias AshEnterprise.Bpmn.Dispatch
  alias AshEnterprise.Process.EngineContext

  require Ash.Query

  @doc "The people who made the change that started the context's instance, or `:unknown`."
  @spec people(map()) :: {:ok, [Ash.UUID.t()]} | :unknown
  def people(%{instance: %{id: instance_id}} = ctx) when is_binary(instance_id) do
    with event_id when is_binary(event_id) <- started_by_event(instance_id, ctx),
         %{} = event <- event(event_id, ctx) do
      from_event(event)
    else
      _nothing -> :unknown
    end
  end

  def people(_ctx), do: :unknown

  @doc """
  The people an audit event names as the actor of its write, `{:ok, []}` when it names
  only a system actor or an automation principal, `:unknown` when it names none.
  """
  @spec from_event(%{user_id: Ash.UUID.t() | nil, metadata: map() | nil}) ::
          {:ok, [Ash.UUID.t()]} | :unknown
  def from_event(%{user_id: user_id, metadata: metadata}) do
    metadata = metadata || %{}

    people =
      [user_id, metadata["impersonator_id"], metadata["on_behalf_of_id"]]
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    cond do
      people != [] -> {:ok, people}
      is_binary(metadata["system_actor"]) -> {:ok, []}
      is_binary(metadata["automation_principal"]) -> {:ok, []}
      true -> :unknown
    end
  end

  defp started_by_event(instance_id, ctx) do
    Dispatch
    |> Ash.Query.for_read(:read, %{}, read_opts(ctx))
    |> Ash.Query.filter(instance_id == ^instance_id and kind == :start and status == :started)
    |> Ash.Query.select([:id, :event_id])
    |> Ash.Query.limit(1)
    |> Ash.read_one!()
    |> case do
      %{event_id: event_id} -> event_id
      nil -> nil
    end
  end

  # The hot log, then the archive: the event may have moved since the dispatch.
  defp event(event_id, ctx) do
    tenant = EngineContext.tenant(ctx)

    Enum.find_value([EventLog, ArchivedEvent], fn log ->
      log
      |> Ash.Query.for_read(:read, %{}, actor: EngineContext.engine_opts(ctx)[:actor])
      |> Ash.Query.filter(id == ^event_id)
      |> Ash.Query.filter(organization_id == ^tenant or is_nil(organization_id))
      |> Ash.Query.select([:id, :user_id, :metadata])
      |> Ash.read_one!()
    end)
  end

  defp read_opts(ctx), do: EngineContext.engine_opts(ctx)
end
