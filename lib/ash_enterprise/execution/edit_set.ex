defmodule AshEnterprise.Execution.EditSet do
  @moduledoc """
  What a governed run wrote, read from where each change is already recorded (ADR 0082,
  second amendment): the review packet's `edits` section, `AshEnterprise.Execution.ReviewPacket`.

    * **Record edits** are the entries of `AshEnterprise.Audit.EventLog` that carry the run's
      correlation id, in chain order: the operation, the resource, the record, and what changed
      as the viewer may be told it (`AshEnterprise.RecordPage.History`: a column the reader may
      not see is left out, a sensitive value says only that it changed).
    * **Records** are those records as the viewer reads them. A record the viewer may not read
      is `:hidden`, a destroyed one `:destroyed`. They are not in the digest.
    * **Files** come from the workspace. Nothing stores a patch yet, so a run that has a
      workspace reports its file edits as `:not_recorded`, which is a gap and never "no
      changes".
    * **Footprint** compares the writes with what the target declares
      (`AshAgent.Effects.Footprint.undeclared/3`), machinery excluded. It is a flag, never a block.
    * **Coverage** is `:complete` only when the log was read whole, the run has run, and every
      part is known. Otherwise it lists why not. An edit set that cannot be read is never an
      empty one.
    * **No events** is a gap too: a run that has run and left nothing under its id may have
      written where the id does not reach, and a reader without the log's grant sees none (the
      grant filters the log rather than refusing it).
    * **Digest** is the keyed digest of the run's own events (their ids and row hashes, in
      sequence order) and the ordered per-file digests, under `AshEnterprise.Execution.DigestKey`.
      `nil` when the set is incomplete or the key is gone: an incomplete set binds nothing.

  Only what carries the correlation id is read. A process the run starts does not inherit it
  (`AshEnterprise.Platform.Correlation`), and a resource with `audit?: false` writes no event, so
  a write there is missing, not absent. The packet says so beside the section.
  """

  alias AshAgent.Digest
  alias AshAgent.Effects.Footprint
  alias AshAgent.Invocation, as: AgentInvocation
  alias AshAgent.Invocation.Info
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{DigestKey, Invocation, Workspace}
  alias AshEnterprise.Provenance.Explainer

  require Ash.Query

  @limit 500
  @shown_records 25
  @fields [:id, :sequence, :hash, :resource, :record_id, :action, :action_type, :correlation_id]

  @type reason ::
          :no_correlation
          | :not_run
          | :unreadable
          | :no_events
          | :more_events
          | :unknown_resource
          | :file_edits_not_recorded
          | :files_unreadable
          | :records_omitted

  @type t :: %{
          edits: [map()] | :unreadable,
          records: [map()],
          files: :none | :not_recorded | :unreadable,
          footprint: %{declared: map() | nil, undeclared: [map()]},
          coverage: :complete | {:incomplete, [reason()]},
          digest: String.t() | nil
        }

  @doc """
  The edit set of `invocation` for the viewer in `opts` (`actor`, `tenant`), given the
  `target` it resolved to (`{:ok, %{resource:, action:}}` or an error).
  """
  @spec read(map(), term(), keyword()) :: t()
  def read(invocation, target, opts) do
    run = read_run(invocation, opts)
    ids = correlation_ids(invocation, run)
    files = files(invocation, opts)

    cond do
      invocation.status in AgentInvocation.open_statuses() -> empty(target, [:not_run])
      ids == [] -> empty(target, [:no_correlation])
      true -> assemble(invocation, target, ids, files, opts)
    end
  end

  # --- reading ---------------------------------------------------------------------------

  defp assemble(invocation, target, ids, files, opts) do
    case read_events(ids, opts) do
      {:ok, events, more?} ->
        writes = Enum.map(events, &write/1)
        unknown? = Enum.any?(writes, &is_binary(&1.resource))

        records = records(events, opts)
        footprint = footprint(target, writes)

        reasons =
          Enum.reject(
            [
              events == [] && :no_events,
              more? && :more_events,
              unknown? && :unknown_resource,
              files == :not_recorded && :file_edits_not_recorded,
              files == :unreadable && :files_unreadable,
              records.omitted? && :records_omitted
            ],
            &(&1 == false)
          )

        %{
          edits: Enum.map(events, &edit/1),
          records: records.shown,
          files: files,
          footprint: footprint,
          coverage: coverage(reasons),
          digest: digest(invocation, events, reasons)
        }

      :unreadable ->
        %{empty(target, [:unreadable]) | edits: :unreadable}
    end
  end

  defp empty(target, reasons) do
    %{
      edits: [],
      records: [],
      files: :none,
      footprint: %{declared: declared(target), undeclared: []},
      coverage: {:incomplete, reasons},
      digest: nil
    }
  end

  defp coverage([]), do: :complete
  defp coverage(reasons), do: {:incomplete, reasons}

  defp read_run(%{run_id: nil}, _opts), do: nil

  defp read_run(%{run_id: run_id}, opts) do
    case Execution.get_agent_run(run_id, opts) do
      {:ok, run} -> run
      {:error, _not_found_or_forbidden} -> nil
    end
  rescue
    _unreadable -> nil
  end

  defp correlation_ids(invocation, run) do
    [run && run.correlation_id, invocation.correlation_id]
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  # One more than the limit says whether there is more: a read cut short is not the whole log.
  defp read_events(ids, opts) do
    EventLog
    |> Ash.Query.for_read(:read, %{}, actor: opts[:actor], tenant: opts[:tenant])
    |> Ash.Query.filter(correlation_id in ^ids)
    |> Ash.Query.select(@fields)
    |> Ash.Query.load([:act, :by, :change])
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.Query.limit(@limit + 1)
    |> Ash.read()
    |> case do
      {:ok, events} -> {:ok, Enum.take(events, @limit), length(events) > @limit}
      {:error, _forbidden_or_failed} -> :unreadable
    end
  rescue
    _raised -> :unreadable
  end

  defp edit(event) do
    %{
      sequence: event.sequence,
      op: event.action_type,
      resource: event.resource,
      record_id: event.record_id,
      act: event.act,
      by: event.by,
      change: event.change
    }
  end

  # --- records ---------------------------------------------------------------------------

  defp records(events, opts) do
    touched =
      events
      |> Enum.group_by(&{&1.resource, &1.record_id})
      |> Enum.map(fn {{resource, id}, some} -> {resource, id, List.last(some).action_type} end)

    {shown, rest} = Enum.split(touched, @shown_records)

    %{
      shown: Enum.map(shown, fn {resource, id, last} -> record(resource, id, last, opts) end),
      omitted?: rest != []
    }
  end

  defp record(resource, id, :destroy, _opts),
    do: %{resource: to_string(resource), id: id, state: :destroyed, fields: %{}}

  defp record(type, id, _last, opts) do
    case module(type) do
      nil ->
        %{resource: to_string(type), id: id, state: :unreadable, fields: %{}}

      resource ->
        read = [actor: opts[:actor], tenant: opts[:tenant], not_found_error?: false]

        case Ash.get(resource, id, read) do
          {:ok, nil} ->
            %{resource: to_string(type), id: id, state: :hidden, fields: %{}}

          {:ok, record} ->
            %{
              resource: to_string(type),
              id: id,
              state: :present,
              fields: fields(resource, record)
            }

          {:error, _forbidden} ->
            %{resource: to_string(type), id: id, state: :hidden, fields: %{}}
        end
    end
  rescue
    _unreadable -> %{resource: to_string(type), id: id, state: :unreadable, fields: %{}}
  end

  # The record's public attributes the reader may see and that are not sensitive.
  defp fields(resource, record) do
    for %{name: name, public?: true} <- Ash.Resource.Info.attributes(resource),
        not Explainer.reads_sensitive?(resource, name),
        value = Map.get(record, name),
        not match?(%Ash.ForbiddenField{}, value),
        not match?(%Ash.NotLoaded{}, value),
        into: %{},
        do: {name, value}
  end

  # --- footprint -------------------------------------------------------------------------

  defp footprint(target, writes) do
    declared = declared(target)

    undeclared =
      case target do
        {:ok, %{resource: resource, action: action}} ->
          machinery = Info.footprint_machinery(Invocation)

          resource
          |> Footprint.derive(action.name)
          |> Footprint.undeclared(Enum.filter(writes, &is_atom(&1.resource)), machinery)

        _unresolved ->
          writes
      end

    %{declared: declared, undeclared: Enum.map(undeclared, &flag/1)}
  end

  defp declared({:ok, %{resource: resource, action: action}}),
    do: Footprint.derive(resource, action.name)

  defp declared(_unresolved), do: nil

  defp flag(%{resource: resource, type: type} = write),
    do: %{resource: to_string(resource), type: type, action: write[:action]}

  defp write(event) do
    %{
      resource: module(event.resource) || to_string(event.resource),
      action: event.action,
      type: event.action_type
    }
  end

  # The resource a log entry names, only if it is a loaded resource of this application: a
  # name that is not an existing atom is not one.
  defp module(type) do
    module = type |> to_string() |> String.to_existing_atom()
    if Ash.Resource.Info.resource?(module), do: module
  rescue
    ArgumentError -> nil
  end

  # --- files -----------------------------------------------------------------------------

  # A run with a workspace has a checkout whose changes nothing records yet.
  defp files(%{run_id: nil}, _opts), do: :none

  defp files(%{run_id: run_id}, opts) do
    Workspace
    |> Ash.Query.for_read(:read, %{}, actor: opts[:actor], tenant: opts[:tenant])
    |> Ash.Query.filter(run_id == ^run_id)
    |> Ash.exists?()
    |> if(do: :not_recorded, else: :none)
  rescue
    _unreadable -> :unreadable
  end

  # --- digest ----------------------------------------------------------------------------

  # Keyed, over the run's own events and nothing else: not the record fields (those move on
  # their own) and not the chain head (it moves with every other write in the tenant).
  defp digest(_invocation, _events, [_ | _]), do: nil

  defp digest(invocation, events, []) do
    case DigestKey.digest_key(invocation) do
      {:ok, key} ->
        Digest.hmac_hex(key, %{
          "events" => Enum.map(events, &[&1.id, &1.hash]),
          "files" => []
        })

      {:error, _no_key} ->
        nil
    end
  end
end
