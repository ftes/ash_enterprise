defmodule AshEnterprise.Process.RecordedSubject do
  @moduledoc """
  An instance's subject as the audit log recorded it.

  A review of a change takes the people it concerns from the event that started it.
  `AshEnterprise.Process.AssignmentResolver` reads a task's exclusions from here when the
  record is not loaded.

  Every event of the record is read, hot log and archive, because the one that started the
  process may carry only what it changed: an extended grant records its new end and not who
  holds it. Read once per task, in the engine's job, as the platform's process actor; never in
  a policy check. A read that fails raises, so the node is tried again.

  This answers who a record named, not what it looked like at a moment. That question has
  stricter rules and is `AshEnterprise.Audit.KnownAt`'s.
  """

  alias AshEnterprise.Audit.{ArchivedEvent, EventLog}
  alias AshEnterprise.Process.EngineContext

  require Ash.Query
  require Logger

  @doc """
  The subject the context's instance names, with every attribute its events wrote, or nil when
  the instance names none or the log holds nothing about it.

  An attribute no event wrote, and a sensitive one (which the log does not hold), keeps the
  struct's default.
  """
  @spec load(map()) :: struct() | nil
  def load(%{instance: %{subject_type: type, subject_id: id}} = ctx)
      when is_binary(type) and is_binary(id) do
    with {:ok, resource} <- resource(type),
         [_ | _] = events <- events(resource, id, ctx) do
      attributes = Ash.Resource.Info.attributes(resource)
      Enum.reduce(events, struct(resource, id: id), &write(&2, &1, resource, attributes))
    else
      _nothing_recorded ->
        Logger.warning("recorded subject: the audit log holds nothing about #{type} #{id}")
        nil
    end
  end

  def load(_ctx), do: nil

  defp resource(type) do
    resource = String.to_existing_atom(type)
    if Ash.Resource.Info.resource?(resource), do: {:ok, resource}, else: :error
  rescue
    ArgumentError -> :error
  end

  # A write made with no tenant is in the untenanted chain, also when the record is a tenant's.
  # The chains share no sequence, so the order is the id's, a UUIDv7 made as the event is
  # inserted. An event archived between the two reads is seen twice, never missed.
  defp events(resource, id, ctx) do
    name = to_string(resource)
    tenant = EngineContext.tenant(ctx)

    for log <- [EventLog, ArchivedEvent],
        event <-
          log
          |> Ash.Query.for_read(:read, %{}, actor: EngineContext.engine_opts(ctx)[:actor])
          |> Ash.Query.filter(resource == ^name and record_id == ^id)
          |> Ash.Query.filter(organization_id == ^tenant or is_nil(organization_id))
          |> Ash.Query.select([:id, :action, :data, :changed_attributes])
          |> Ash.read!() do
      event
    end
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.id)
  end

  # `changed_attributes` is what the action wrote beyond its input; `data` is the input, in
  # which a name is an attribute's only when the action accepts it.
  defp write(subject, event, resource, attributes) do
    accepted = accepted(resource, event.action)

    Enum.reduce(attributes, subject, fn attribute, subject ->
      name = to_string(attribute.name)

      case {event.changed_attributes, event.data} do
        _any when attribute.sensitive? -> subject
        {%{^name => value}, _data} -> put(subject, attribute, value)
        {_changed, %{^name => value}} -> put(subject, attribute, value, accepted)
        _neither -> subject
      end
    end)
  end

  defp accepted(resource, action) do
    name = to_string(action)

    resource
    |> Ash.Resource.Info.actions()
    |> Enum.find(%{}, &(to_string(&1.name) == name))
    |> Map.get(:accept)
    |> List.wrap()
  end

  defp put(subject, attribute, value, accepted),
    do: if(attribute.name in accepted, do: put(subject, attribute, value), else: subject)

  defp put(subject, attribute, nil), do: Map.put(subject, attribute.name, nil)

  defp put(subject, attribute, value) do
    case Ash.Type.cast_from_embedded(attribute.type, value, attribute.constraints) do
      {:ok, value} -> Map.put(subject, attribute.name, value)
      _error -> subject
    end
  end
end
