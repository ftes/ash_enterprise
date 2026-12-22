defmodule AshEnterprise.Audit.KnownAt do
  @moduledoc """
  What this application had recorded about a record by a given moment.

  Anything judged against the past (a backtest, a replay) has to see the past as it was
  recorded then, not as it reads now. Reading by event time does not give that: something
  entered on Friday and dated Monday was not known on Tuesday. So the clock here is the audit
  chain's `sequence`, which is commit order within one tenant
  (`AshEnterprise.Audit.EventSource`).

      {:ok, cutoff} = KnownAt.cutoff(~U[2026-12-01 09:00:00Z], tenant: org, actor: auditor)
      {:ok, snapshots} = KnownAt.snapshots(Bpmn.Instance, cutoff, actor: auditor)

  A cutoff is a sequence, so the same cutoff gives the same snapshots and digests however
  many events land later. Only a purge of what it read changes them, and the digest shows it. Both reads run as the `:actor` given, over the hot log and the
  archive together, and refuse an actor who may not read every event they touch.

  ## From an instant to a sequence

  `occurred_at` cannot answer "recorded by when": it is the record's own timestamp, which a
  host may date as it likes. An event's id can. It is a UUIDv7 made as the event is inserted,
  so it carries the wall clock of the recording, to the millisecond. The cutoff is the last
  event before the first one whose id was made after the instant.

  Two small leaks remain, and the log cannot show either. A write still uncommitted at the
  instant counts as known, because the log holds no commit time. So does a write from a node
  whose clock runs slow, by as much as it is slow. Both are bounded by the first event recorded
  with a later id, and neither depends on a date anybody typed. For the same reason, an instant
  only a transaction's length ago can resolve further on when asked again.

  ## What it refuses

    * `:no_commit_order` - no tenant: that chain is not in commit order.
    * `:future` - the instant has not happened.
    * `:before_history` - the log holds nothing from that far back. Not the same as "there
      were no records".
    * `:not_audited` - the resource writes no events here.
    * `:partly_audited` - one of the resource's own writes skips the log (`ignore_actions`, or a
      bulk seed), so what the log last says may have been overwritten.
    * `:temporal` - a temporal resource has a second time axis this fold does not model.

  ## What an event cannot prove

  See `t:AshEnterprise.Audit.KnownAt.Snapshot.field/0`. A sensitive value is logged as
  `nil`, so it reads as `:redacted`. A create on a record that already exists is an upsert
  that matched: the log holds what it would have inserted, not which of those it wrote, so
  those attributes read as `:upsert` until something writes them again.

  A write made with no tenant is in the untenanted chain, even when the record is a tenant's.
  Such events are looked for, and what they wrote reads as `:outside_tenant` until the tenant's
  own chain writes it again. A record no tenant event names is not returned at all: people and
  organizations, for example, are written outside any tenant.

  A value written around Ash (a migration's backfill, raw SQL) is in no event and cannot be
  noticed.
  """

  # GAP: a chained log's records as recorded by a past moment (lukegalea/ash_events_chain#7)

  alias AshEnterprise.Audit.{ArchivedEvent, EventLog, EventSource}
  alias AshEnterprise.Audit.KnownAt.{Cutoff, Snapshot}
  alias AshEnterprise.Platform.SystemActor

  require Ash.Query

  @digest_version "audit.known_at.v1"
  @position [:id, :sequence, :previous_hash]
  @recorded [:id, :sequence, :hash, :record_id, :action, :action_type, :data, :changed_attributes]

  @type refusal ::
          :no_commit_order
          | :future
          | :before_history
          | :not_audited
          | :partly_audited
          | :temporal

  @doc "The last event recorded by `instant` in the `:tenant`'s chain, read as `:actor`."
  @spec cutoff(DateTime.t(), keyword()) :: {:ok, Cutoff.t()} | {:error, refusal() | term()}
  def cutoff(%DateTime{} = instant, opts) do
    tenant = Keyword.fetch!(opts, :tenant)

    cond do
      EventSource.order_guarantee(tenant) != :commit_order -> {:error, :no_commit_order}
      DateTime.after?(instant, DateTime.utc_now()) -> {:error, :future}
      true -> resolve(instant, tenant, opts)
    end
  end

  @doc """
  Every record of `resource` that had been recorded by the cutoff, destroyed ones included,
  ordered by id.

  Folds the resource's whole history up to the cutoff in memory: for a job, not a request.
  """
  @spec snapshots(module(), Cutoff.t(), keyword()) ::
          {:ok, [Snapshot.t()]} | {:error, refusal() | term()}
  def snapshots(resource, %Cutoff{} = cutoff, opts) do
    with :ok <- readable(resource),
         {:ok, events} <- events(resource, cutoff, opts, & &1) do
      {:ok,
       events
       |> Enum.group_by(fn {_chain, event} -> event.record_id end)
       |> Enum.sort()
       |> Enum.map(fn {_id, events} -> fold(resource, events, cutoff) end)}
    end
  end

  @doc "One record as recorded by the cutoff, or `{:ok, nil}` when no event names it."
  @spec snapshot(module(), Ash.UUID.t(), Cutoff.t(), keyword()) ::
          {:ok, Snapshot.t() | nil} | {:error, refusal() | term()}
  def snapshot(resource, record_id, %Cutoff{} = cutoff, opts) do
    with :ok <- readable(resource),
         {:ok, events} <-
           events(resource, cutoff, opts, &Ash.Query.filter(&1, record_id == ^record_id)) do
      {:ok, if(events != [], do: fold(resource, events, cutoff))}
    end
  end

  # --- the cutoff --------------------------------------------------------------

  defp resolve(instant, tenant, opts) do
    with {:ok, oldest} when not is_nil(oldest) <- first_event(tenant, opts, & &1),
         {:ok, later} <-
           first_event(tenant, opts, &Ash.Query.filter(&1, id >= ^first_id_after(instant))),
         {:ok, sequence} <- sequence_before(later, tenant, opts),
         true <- oldest.sequence <= sequence do
      history = if oldest.previous_hash in [nil, ""], do: :complete, else: :purged
      {:ok, %Cutoff{tenant: tenant, instant: instant, sequence: sequence, history: history}}
    else
      {:ok, nil} -> {:error, :before_history}
      false -> {:error, :before_history}
      {:error, error} -> {:error, error}
    end
  end

  # The lowest UUIDv7 of the millisecond after `instant`: Postgres compares uuids bytewise,
  # and the first 48 bits are the Unix time in milliseconds.
  defp first_id_after(instant) do
    Ash.UUIDv7.encode(
      <<DateTime.to_unix(instant, :millisecond) + 1::48, 7::4, 0::12, 2::2, 0::62>>
    )
  end

  defp sequence_before(%{sequence: sequence}, _tenant, _opts), do: {:ok, sequence - 1}

  defp sequence_before(nil, tenant, opts) do
    with {:ok, events} <- read_both(tenant, opts, &edge(&1, :desc)) do
      {:ok, events |> Enum.map(& &1.sequence) |> Enum.max()}
    end
  end

  defp first_event(tenant, opts, narrow) do
    with {:ok, events} <- read_both(tenant, opts, &(&1 |> narrow.() |> edge(:asc))) do
      {:ok, Enum.min_by(events, & &1.sequence, fn -> nil end)}
    end
  end

  defp edge(query, direction) do
    query
    |> Ash.Query.select(@position)
    |> Ash.Query.sort(sequence: direction)
    |> Ash.Query.limit(1)
  end

  # --- the events --------------------------------------------------------------

  defp readable(resource) do
    cond do
      Ash.Resource.Info.temporal?(resource) -> {:error, :temporal}
      not EventSource.audited?(resource) -> {:error, :not_audited}
      writes_outside_log?(resource) -> {:error, :partly_audited}
      true -> :ok
    end
  end

  defp writes_outside_log?(resource) do
    ignored = AshEvents.Events.Info.events_ignore_actions!(resource)

    logged? =
      case AshEvents.Events.Info.events_only_actions(resource) do
        {:ok, only} -> &(&1 in only and &1 not in ignored)
        :error -> &(&1 not in ignored)
      end

    resource
    |> Ash.Resource.Info.actions()
    |> Enum.any?(&(&1.type in [:create, :update, :destroy] and not logged?.(&1.name)))
  end

  defp events(resource, cutoff, opts, narrow) do
    name = to_string(resource)

    recorded = fn query ->
      query |> Ash.Query.select(@recorded) |> Ash.Query.filter(resource == ^name)
    end

    with {:ok, chain} <-
           read_both(
             cutoff.tenant,
             opts,
             &(&1 |> recorded.() |> Ash.Query.filter(sequence <= ^cutoff.sequence) |> narrow.())
           ),
         {:ok, outside} <- outside_tenant(chain, cutoff, recorded) do
      {:ok, interleave(ordered(chain), ordered(outside))}
    end
  end

  # The same records' events in the untenanted chain. Read as the system: a tenant's auditor may
  # not read that chain, and all they learn from it is that their own record was written there.
  defp outside_tenant([], _cutoff, _recorded), do: {:ok, []}

  defp outside_tenant(chain, cutoff, recorded) do
    ids = chain |> Enum.map(& &1.record_id) |> Enum.uniq()
    boundary = first_id_after(cutoff.instant)

    read_both(nil, [actor: SystemActor.process()], fn query ->
      query
      |> recorded.()
      |> Ash.Query.filter(is_nil(organization_id) and record_id in ^ids and id < ^boundary)
    end)
  end

  defp ordered(events) do
    events
    |> Enum.uniq_by(& &1.sequence)
    |> Enum.sort_by(& &1.sequence)
    # The hot log loads this as an atom and the archive as a string.
    |> Enum.map(&%{&1 | action_type: to_string(&1.action_type)})
  end

  # `{:tenant | :outside, event}` in the order recorded. The chains share no order but the clock
  # in the ids; within the tenant's chain the sequence stays the authority.
  defp interleave(chain, outside) do
    {chain, _latest} =
      Enum.map_reduce(chain, "", fn event, latest ->
        latest = max(latest, event.id)
        {{latest, {:tenant, event}}, latest}
      end)

    (chain ++ Enum.map(outside, &{&1.id, {:outside, &1}}))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  # The hot log first: an event archived between the two reads is then seen twice, never
  # missed.
  defp read_both(tenant, opts, build) do
    with {:ok, hot} <- read(EventLog, tenant, opts, build),
         {:ok, archived} <- read(ArchivedEvent, tenant, opts, build) do
      {:ok, hot ++ archived}
    end
  end

  # `:error`: a reader the policies would hide events from is refused. A filtered read would
  # answer with the rest of the log, and a hidden event would pass for one never recorded.
  defp read(log, tenant, opts, build) do
    log
    |> Ash.Query.for_read(:read, %{}, actor: opts[:actor], tenant: tenant)
    |> build.()
    |> Ash.read(authorize_with: :error)
  end

  # --- the fold ----------------------------------------------------------------

  defp fold(resource, events, cutoff) do
    attributes = Ash.Resource.Info.attributes(resource)
    state = Enum.reduce(events, nil, &apply_event(&1, &2, resource, cutoff))
    last = for({:tenant, event} <- events, do: event) |> List.last()

    %Snapshot{
      resource: resource,
      record_id: last.record_id,
      destroyed?: state.destroyed?,
      fields:
        Map.new(attributes, &{&1.name, Map.get(state.written, &1.name, unwritten(&1, state))}),
      last_sequence: last.sequence,
      digest: digest(resource, last.record_id, events)
    }
  end

  defp apply_event({:outside, event}, state, resource, _cutoff) do
    (state || incomplete())
    |> overlay(unproven(event, resource, :outside_tenant))
    |> destroy(event, action(event, resource))
  end

  defp apply_event({:tenant, %{action_type: "create"} = event}, state, resource, cutoff) do
    action = action(event, resource)

    cond do
      # Whatever the action declares: a caller can ask for an upsert as an option.
      match?(%{destroyed?: false}, state) ->
        overlay(state, unproven(event, resource, :upsert))

      # The create this one may have matched could be among the purged events.
      is_nil(state) and cutoff.history == :purged and upsert?(action) ->
        overlay(incomplete(), unproven(event, resource, :upsert))

      true ->
        overlay(
          %{destroyed?: false, unwritten: :never_written, written: %{}},
          writes(event, action, resource)
        )
    end
  end

  defp apply_event({:tenant, event}, state, resource, _cutoff) do
    action = action(event, resource)
    (state || incomplete()) |> overlay(writes(event, action, resource)) |> destroy(event, action)
  end

  # A soft destroy leaves the row, marked by the attribute it wrote.
  defp destroy(state, _event, %{soft?: true}), do: state
  defp destroy(state, %{action_type: "destroy"}, _action), do: %{state | destroyed?: true}
  defp destroy(state, _event, _action), do: state

  defp action(event, resource) do
    name = to_string(event.action)
    Enum.find(Ash.Resource.Info.actions(resource), &(to_string(&1.name) == name))
  end

  # The database fills these in, after the event is written.
  defp unwritten(%{generated?: true}, _state), do: {:unknown, :generated}
  defp unwritten(_attribute, state), do: state.unwritten

  defp incomplete,
    do: %{destroyed?: false, unwritten: {:unknown, :history_incomplete}, written: %{}}

  defp overlay(state, fields), do: %{state | written: Map.merge(state.written, fields)}

  defp upsert?(%{upsert?: upsert?}), do: upsert?
  # An action that no longer exists may have been one.
  defp upsert?(_action), do: true

  # Every attribute the event names, as unknown for `reason`.
  defp unproven(event, resource, reason) do
    for attribute <- Ash.Resource.Info.attributes(resource),
        name = to_string(attribute.name),
        is_map_key(event.data || %{}, name) or is_map_key(event.changed_attributes || %{}, name),
        into: %{} do
      if attribute.primary_key?,
        do: {attribute.name, {:known, event.record_id}},
        else: {attribute.name, {:unknown, reason}}
    end
  end

  # `changed_attributes` is what the action wrote beyond its input; `data` is the input as
  # submitted, arguments included.
  defp writes(event, action, resource) do
    for attribute <- Ash.Resource.Info.attributes(resource),
        field = written(to_string(attribute.name), event, action, attribute),
        into: %{},
        do: {attribute.name, field}
  end

  defp written(name, event, action, attribute) do
    case {event.changed_attributes, event.data} do
      {%{^name => _value}, _data} when attribute.sensitive? -> {:unknown, :redacted}
      {_changed, %{^name => _value}} when attribute.sensitive? -> {:unknown, :redacted}
      {%{^name => value}, _data} -> restore(:known, value, attribute)
      {_changed, %{^name => value}} -> submitted(value, action, attribute)
      _neither -> nil
    end
  end

  # An argument that shares an attribute's name says nothing about the attribute.
  defp submitted(value, action, attribute) do
    if attribute.name in List.wrap(action && Map.get(action, :accept)),
      do: restore(:submitted, value, attribute),
      else: {:unknown, :argument}
  end

  defp restore(tag, nil, _attribute), do: {tag, nil}

  defp restore(tag, value, attribute) do
    case Ash.Type.cast_from_embedded(attribute.type, value, attribute.constraints) do
      {:ok, restored} -> {tag, restored}
      _error -> {:unknown, :uncastable}
    end
  rescue
    # A type whose shape has changed since can raise on an old value.
    _error -> {:unknown, :uncastable}
  end

  defp digest(resource, record_id, events) do
    [
      @digest_version,
      inspect(resource),
      record_id | Enum.map(events, fn {_chain, event} -> event.hash end)
    ]
    |> Enum.join("|")
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end
end
