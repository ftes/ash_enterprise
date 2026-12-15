defmodule AshEnterprise.RecordPage.History do
  @moduledoc """
  What an audit event says to the person who reads it: what kind of act it was, who did it
  and what it changed, from what to what. Three calculations of
  `AshEnterprise.Audit.EventLog` draw it (`AshEnterprise.RecordPage.Told`), and
  a record's page lists them, newest first (`AshEnterprise.RecordPage.Page.related!/3`).

  ## What it says, and to whom

  Reading the log takes a grant of its own, and that grant is not one over the record. So a
  change is told only as far as the reader may read the record now:

    * one they may not read, or that is gone, has no changes told;
    * a column they may not see is not in the answer, neither its old value nor its new one.
      For a secured column, that it changed at all is what its grant withholds (ADR 0078,
      section 6), so nothing says so;
    * a sensitive value is not in the log, so the answer says that it changed and no more.

  A person is named only to a reader who may read that person
  (`AshEnterprise.Provenance.Labels`), and an act somebody did in another's name says both.

  ## What it does not claim

  The log holds what each write set, and not what was there before. The old value is the one
  that the last event before it set, so it is missing where no event the reader has says it:
  it was written before the last 500 events, or before the log's hot window. The new value
  then stands alone.

  A create of a record that is already there matched it and may have written some of what it
  carried, or none: it reads "Recorded again" and tells no values, and what it carried is not
  anybody's old value.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias Ash.Resource.Info
  alias AshA2ui.TypeMapper
  alias AshEnterprise.Audit.{ArchivedEvent, EventLog}
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Provenance.Explainer
  alias AshEnterprise.Provenance.Labels, as: People
  alias AshEnterprise.RecordPage
  alias AshEnterprise.RecordPage.Page

  require Ash.Query

  @earlier 500
  @longest 80
  @written ~w(modified_on created_on)a
  @recorded ~w(id sequence resource record_id action_type data changed_attributes)a

  @type told :: %{act: String.t(), by: String.t(), change: String.t()}

  @doc "The fields of an event that `tell/2` reads."
  @spec reads() :: [atom()]
  def reads, do: @recorded ++ [:metadata, :user_id]

  @doc "What each of `events` says to the reader in `context`, in the same order."
  @spec tell([Ash.Resource.record()], %{actor: term(), tenant: term()}) :: [told()]
  def tell(events, context) do
    reader = [actor: context.actor, tenant: context.tenant]
    locale = Labels.locale(context.actor)

    Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fn ->
      people = people(events, reader)

      told =
        events
        |> Enum.group_by(&{to_string(&1.resource), &1.record_id})
        |> Enum.flat_map(fn {{type, id}, some} -> of_record(type, id, some, reader, locale) end)
        |> Map.new()

      for event <- events do
        {act, change} = Map.fetch!(told, event.id)
        %{act: act(act), by: by(event, people), change: change}
      end
    end)
  end

  defp act(:create), do: gettext("Created")
  defp act(:again), do: gettext("Recorded again")
  defp act(:update), do: gettext("Changed")
  defp act(:destroy), do: gettext("Removed")

  # --- who did it -------------------------------------------------------------------------

  defp by(event, people) do
    case {People.agent_label(event, people), People.user_label(impersonator(event), people)} do
      {{:ok, person}, {:ok, operator}} ->
        gettext("%{operator}, in the name of %{person}", operator: operator, person: person)

      {{:ok, agent}, :not_recorded} ->
        agent

      {:not_recorded, _operator} ->
        gettext("Not recorded")
    end
  end

  defp impersonator(%{metadata: metadata}), do: (metadata || %{})["impersonator_id"]

  # Everybody the events name, read once each: what the labels are looked up in.
  defp people(events, reader) do
    ctx = %{actor: reader[:actor], tenant: reader[:tenant], cache: %{}}

    ids = for event <- events, id <- [event.user_id, impersonator(event)], id, uniq: true, do: id
    %{ctx | cache: Map.new(ids, &{{:user, &1}, People.user_label(&1, ctx)})}
  end

  # --- what it changed --------------------------------------------------------------------

  # `{event id, {act, change}}` for each of the events of one record.
  defp of_record(type, id, events, reader, locale) do
    resource = resource(type)
    record = resource && readable(resource, id, reader)
    columns = if record, do: columns(resource, record, reader[:actor], locale), else: []
    newest = events |> Enum.map(& &1.sequence) |> Enum.max()
    history = earlier(type, id, newest, reader)
    cut? = cut?(history, resource, id, reader)

    for event <- events do
      before = Enum.filter(history, &(&1.sequence < event.sequence))
      {event.id, told(event.action_type, event, {before, cut?}, columns)}
    end
  end

  # Whether an earlier event may be missing: past the 500 read, or in the archive.
  defp cut?(history, _resource, _id, _reader) when length(history) == @earlier, do: true
  defp cut?(_history, nil, _id, _reader), do: false
  defp cut?(_history, resource, id, reader), do: archived?(resource, id, reader)

  defp told(:create, _event, {[], false}, _columns), do: {:create, ""}
  defp told(:create, _event, _before, _columns), do: {:again, ""}
  defp told(:destroy, _event, _before, _columns), do: {:destroy, ""}
  defp told(:update, event, before, columns), do: {:update, changes(event, before, columns)}

  defp resource(type) do
    Enum.find_value(Explore.all(), &(to_string(&1.resource) == type && &1.resource))
  end

  defp readable(resource, id, reader) do
    case Ash.get(resource, id, reader ++ [not_found_error?: false]) do
      {:ok, record} -> record
      {:error, _not_theirs} -> nil
    end
  end

  # Newest first, the events on the page included.
  defp earlier(type, id, sequence, reader) do
    EventLog
    |> of(type, id, reader)
    |> Ash.Query.filter(sequence <= ^sequence)
    |> Ash.Query.select(@recorded)
    |> Ash.Query.sort(sequence: :desc)
    |> Ash.Query.limit(@earlier)
    |> Ash.read!()
  end

  @doc "Whether the log has events of the record that the reader may read."
  @spec any?(Ash.Resource.t(), Ash.UUID.t(), keyword()) :: boolean()
  def any?(resource, id, reader), do: EventLog |> of(resource, id, reader) |> Ash.exists?()

  @doc "Whether the log's archive has events of the record that the reader may read."
  @spec archived?(Ash.Resource.t(), Ash.UUID.t(), keyword()) :: boolean()
  def archived?(resource, id, reader),
    do: ArchivedEvent |> of(resource, id, reader) |> Ash.exists?()

  defp of(log, type, id, reader) do
    type = to_string(type)

    log
    |> Ash.Query.for_read(:read, %{}, reader)
    |> Ash.Query.filter(resource == ^type and record_id == ^id)
  end

  # What may be said to have changed: the record's own columns, as its page shows them, and
  # the links to other records, of which only that they changed.
  defp columns(resource, record, actor, locale) do
    of_its_own =
      for %{name: name} <- Page.columns(resource),
          name not in @written,
          not match?(%Ash.ForbiddenField{}, Map.get(record, name)) do
        %{
          keys: [Atom.to_string(name), "encrypted_#{name}"],
          label: Labels.field(name, locale),
          value: value(resource, name, locale)
        }
      end

    links =
      for %{type: :belongs_to, name: name, source_attribute: key, destination: type} <-
            Page.relationships(resource).one,
          not is_nil(RecordPage.key_for(type, actor)),
          do: %{keys: [Atom.to_string(key)], label: Labels.field(name, locale), value: nil}

    of_its_own ++ links
  end

  defp changes(event, before, columns) do
    columns
    |> Enum.filter(fn column -> Enum.any?(column.keys, &set?(event, &1)) end)
    |> Enum.map(&change(&1, event, before))
    |> Enum.reject(&is_nil/1)
    |> Enum.join("; ")
  end

  defp change(%{value: nil, label: label}, _event, _before),
    do: gettext("%{field} changed", field: label)

  defp change(%{keys: [key | _sealed], label: label, value: value}, event, {before, cut?}) do
    new = event |> recorded(key) |> value.()

    case {new, before |> old(key, cut?) |> was(value)} do
      {same, same} -> nil
      {:long, _old} -> gettext("%{field} changed", field: label)
      {_new, :long} -> gettext("%{field} changed", field: label)
      {new, :unknown} -> gettext("%{field}: %{new}", field: label, new: new)
      {new, old} -> gettext("%{field}: %{old} → %{new}", field: label, old: old, new: new)
    end
  end

  defp was({:ok, recorded}, value), do: value.(recorded)
  defp was(:unknown, _value), do: :unknown

  # What the last event to set it set it to. A create that found the record there may not
  # have written what it carried.
  defp old([], _key, _cut?), do: :unknown

  defp old([event | older], key, cut?) do
    cond do
      not set?(event, key) -> old(older, key, cut?)
      event.action_type == :create and (older != [] or cut?) -> :unknown
      true -> {:ok, recorded(event, key)}
    end
  end

  # An attribute an action took as input is in `data`; the rest is in `changed_attributes`.
  defp set?(event, key),
    do: is_map_key(event.changed_attributes || %{}, key) or is_map_key(event.data || %{}, key)

  defp recorded(event, key) do
    case event.changed_attributes || %{} do
      %{^key => value} -> value
      _otherwise -> (event.data || %{})[key]
    end
  end

  # --- in words ---------------------------------------------------------------------------

  # How a column's recorded value reads, or `nil` for a column of which the log holds none.
  defp value(resource, name, locale) do
    attribute = Info.attribute(resource, name)

    if attribute && not Explainer.reads_sensitive?(resource, name) do
      choices = TypeMapper.choices(resource, name)
      context = TypeMapper.choice_context(resource, name)

      &in_words(attribute, &1, {choices, context, locale})
    end
  end

  defp in_words(attribute, recorded, {choices, context, locale}) do
    case Ash.Type.cast_from_embedded(attribute.type, recorded, attribute.constraints) do
      {:ok, value} -> words(value, choices, context, locale)
      _unreadable -> :long
    end
  end

  defp words(nil, _choices, _context, _locale), do: "—"

  defp words(value, choices, context, locale) when is_atom(value) do
    case List.keyfind(choices, value, 0) do
      {_value, label} -> Labels.choice(label, context, locale)
      nil when value == true -> gettext("Yes")
      nil when value == false -> gettext("No")
      nil -> to_string(value)
    end
  end

  # As a day reads elsewhere on the page, with its year: a value may be years away.
  defp words(%DateTime{} = at, _choices, _context, locale),
    do: "#{words(LocalTime.date(at), [], nil, locale)} #{LocalTime.time(at)}"

  defp words(%Date{} = date, _choices, _context, locale),
    do: "#{LocalTime.day(date, locale)} #{date.year}"

  defp words(value, _choices, _context, _locale) do
    text = if String.Chars.impl_for(value), do: to_string(value), else: ""
    if text != "" and String.length(text) <= @longest, do: text, else: :long
  end
end
