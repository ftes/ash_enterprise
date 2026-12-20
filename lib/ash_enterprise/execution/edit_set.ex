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
    * **Files** are the run's patch set (`AshEnterprise.Execution.FilePatch`): per changed path,
      the kind of change, the counts, the keyed digest and whether the path is inside the
      mission's write scope. A file too large to keep shows as its path, digests and a marker.
      A run that has a workspace and no recorded patch set reports its file edits as
      `:not_recorded`, which is a gap and never "no changes". A file's patch is read on demand
      (`file_patch/3`).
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
      It is read with the engine's authority, so it is the same whoever looks, and shown only
      when the viewer reads the whole set. `nil` when the set is incomplete or the key is gone:
      an incomplete set binds nothing. `current_digest/2` and `stale_reason/2` are what an
      approval binds and checks (`Invocation.approved_edit_set_digest`).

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
  alias AshEnterprise.Execution.{DigestKey, FilePatch, Invocation, Mission, Workspace}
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
          | :partly_hidden
          | :no_key
          | :records_omitted

  @type t :: %{
          edits: [map()] | :unreadable,
          records: [map()],
          files: :none | :not_recorded | :unreadable | [map()],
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

    cond do
      invocation.status in AgentInvocation.open_statuses() -> empty(target, [:not_run])
      ids == [] -> empty(target, [:no_correlation])
      true -> assemble(invocation, target, ids, run, opts)
    end
  end

  @doc """
  The keyed digest of `invocation`'s edit set as it stands now, read with the engine's
  authority: `{:ok, digest}`, or `{:incomplete, reasons}` when the set cannot be established
  whole (not run yet, no correlation id, no events, more than were read, a patch set not
  recorded or not readable, no key). An incomplete set has no digest.
  """
  @spec current_digest(map(), term()) :: {:ok, String.t()} | {:incomplete, [reason()]}
  def current_digest(invocation, tenant) do
    opts = [authorize?: false, tenant: tenant]
    run = read_run(invocation, opts)
    ids = correlation_ids(invocation, run)

    cond do
      invocation.status in AgentInvocation.open_statuses() ->
        {:incomplete, [:not_run]}

      ids == [] ->
        {:incomplete, [:no_correlation]}

      true ->
        with {:ok, events, more?} <- read_events(ids, opts, false),
             files when is_list(files) or files == :none <-
               read_files(run, invocation, opts, false) do
          reasons =
            Enum.reject([events == [] && :no_events, more? && :more_events], &(&1 == false))

          sealed_digest(invocation, events, files, reasons)
        else
          :unreadable -> {:incomplete, [:unreadable]}
          :not_recorded -> {:incomplete, [:file_edits_not_recorded]}
        end
    end
  end

  @doc """
  Why the edit set bound to `invocation`'s approval no longer holds, or `nil`: `"edit_set_changed"`
  when the digest read now differs from the bound one, `"edit_set_unreadable"` when it cannot be
  established now. Nothing bound is nothing to check.
  """
  @spec stale_reason(map(), term()) :: String.t() | nil
  def stale_reason(%{approved_edit_set_digest: bound} = invocation, tenant)
      when is_binary(bound) and bound != "" do
    case current_digest(invocation, tenant) do
      {:ok, ^bound} -> nil
      {:ok, _other} -> "edit_set_changed"
      {:incomplete, _reasons} -> "edit_set_unreadable"
    end
  end

  def stale_reason(_invocation, _tenant), do: nil

  @doc """
  The patch of one file of the run, read as the viewer: `{:ok, text}`, `:too_large` for a
  file kept as a marker, `:hidden` when there is no such file the viewer may read, or `:erased`
  once the run's scope is shredded.
  """
  @spec file_patch(String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | :too_large | :hidden | :erased
  def file_patch(run_id, path, opts) do
    FilePatch
    |> Ash.Query.for_read(:read, %{}, actor: opts[:actor], tenant: opts[:tenant])
    |> Ash.Query.filter(run_id == ^run_id and path == ^path)
    |> Ash.Query.load(:patch)
    |> Ash.read_one()
    |> case do
      {:ok, %{too_large: true}} -> :too_large
      {:ok, %{patch: patch}} when is_binary(patch) -> {:ok, patch}
      {:ok, %{}} -> :erased
      _none_or_forbidden -> :hidden
    end
  rescue
    _unreadable -> :hidden
  end

  # --- reading ---------------------------------------------------------------------------

  defp assemble(invocation, target, ids, run, opts) do
    files = read_files(run, invocation, opts, true)

    case read_events(ids, opts, true) do
      {:ok, events, more?} ->
        writes = Enum.map(events, &write/1)
        records = records(events, opts)
        footprint = footprint(target, writes)
        system = current_digest(invocation, opts[:tenant])

        reasons =
          reasons(events, more?, writes, files, records, partly_hidden?(ids, events, opts))

        %{
          edits: Enum.map(events, &edit/1),
          records: records.shown,
          files: files,
          footprint: footprint,
          coverage: coverage(reasons),
          digest: if(reasons == [], do: digest_of(system))
        }

      :unreadable ->
        %{empty(target, [:unreadable]) | edits: :unreadable}
    end
  end

  # The digest is read with the engine's authority, the set shown as the viewer: a viewer who
  # reads fewer events than exist is told so, and the digest is not offered as theirs.
  defp partly_hidden?(ids, events, opts) do
    case read_events(ids, [authorize?: false, tenant: opts[:tenant]], false) do
      {:ok, all, _more?} -> length(all) != length(events)
      :unreadable -> true
    end
  end

  defp reasons(events, more?, writes, files, records, partly_hidden?) do
    Enum.reject(
      [
        events == [] && :no_events,
        more? && :more_events,
        Enum.any?(writes, &is_binary(&1.resource)) && :unknown_resource,
        files == :not_recorded && :file_edits_not_recorded,
        files == :unreadable && :files_unreadable,
        partly_hidden? && :partly_hidden,
        records.omitted? && :records_omitted
      ],
      &(&1 == false)
    )
  end

  defp digest_of({:ok, digest}), do: digest
  defp digest_of(_incomplete), do: nil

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
    case Execution.get_agent_run(run_id, Keyword.take(opts, [:actor, :tenant, :authorize?])) do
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
  # `shown?` loads what the viewer is told; the digest needs only the ids and hashes.
  defp read_events(ids, opts, shown?) do
    query =
      EventLog
      |> Ash.Query.for_read(:read, %{}, Keyword.take(opts, [:actor, :tenant, :authorize?]))
      |> Ash.Query.filter(correlation_id in ^ids)
      |> Ash.Query.select(@fields)
      |> Ash.Query.sort(sequence: :asc)
      |> Ash.Query.limit(@limit + 1)

    query = if shown?, do: Ash.Query.load(query, [:act, :by, :change]), else: query

    case Ash.read(query) do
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

  # The run's patch set. A run with a workspace and no recorded patches has a checkout whose
  # changes nothing recorded: a gap. `shown?` adds where each path stands against the mission's
  # write scope.
  defp read_files(_run, %{run_id: nil}, _opts, _shown?), do: :none

  defp read_files(run, %{run_id: run_id}, opts, shown?) do
    reader = Keyword.take(opts, [:actor, :tenant, :authorize?])

    patches =
      FilePatch
      |> Ash.Query.for_read(:read, %{}, reader)
      |> Ash.Query.filter(run_id == ^run_id)
      |> Ash.Query.sort(seq: :asc)
      |> Ash.read!()

    cond do
      patches != [] -> Enum.map(patches, &file(&1, if(shown?, do: scope_paths(run, reader))))
      workspace?(run_id, reader) -> :not_recorded
      true -> :none
    end
  rescue
    _unreadable -> :unreadable
  end

  defp workspace?(run_id, reader) do
    Workspace
    |> Ash.Query.for_read(:read, %{}, reader)
    |> Ash.Query.filter(run_id == ^run_id)
    |> Ash.exists?()
  end

  defp file(patch, scope_paths) do
    %{
      seq: patch.seq,
      path: patch.path,
      from_path: patch.from_path,
      change: patch.change,
      additions: patch.additions,
      deletions: patch.deletions,
      digest: patch.patch_digest,
      too_large: patch.too_large,
      within_scope: within_scope([patch.path, patch.from_path], scope_paths)
    }
  end

  # The mission's `write_scope["paths"]`: an entry is a path, or a directory with a trailing
  # slash. A run with no mission, or a mission naming no paths, has no scope to compare with.
  defp scope_paths(%{mission_id: mission_id} = run, reader) when is_binary(mission_id) do
    case Ash.get(Mission, run.mission_id, Keyword.put(reader, :not_found_error?, false)) do
      {:ok, %{write_scope: %{"paths" => [_ | _] = paths}}} -> paths
      _none -> nil
    end
  end

  defp scope_paths(_run, _reader), do: nil

  @doc """
  Whether `path` is inside the mission's write scope `paths`: an entry is a path, a directory
  with a trailing slash, or a directory with a trailing `/**`. `:unknown` with no scope to
  compare with. A renamed file is inside only if both its old and its new path are.
  """
  @spec within_scope(String.t() | [String.t()], [String.t()] | nil) :: :yes | :no | :unknown
  def within_scope(_paths, nil), do: :unknown

  def within_scope(touched, paths) do
    touched
    |> List.wrap()
    |> Enum.reject(&is_nil/1)
    |> Enum.all?(fn path -> Enum.any?(paths, &covers?(&1, path)) end)
    |> if(do: :yes, else: :no)
  end

  defp covers?(entry, path) do
    cond do
      entry == path ->
        true

      String.ends_with?(entry, "/**") ->
        String.starts_with?(path, String.trim_trailing(entry, "**"))

      String.ends_with?(entry, "/") ->
        String.starts_with?(path, entry)

      true ->
        false
    end
  end

  # --- digest ----------------------------------------------------------------------------

  # Keyed, over the run's own events and the ordered per-file digests: not the record fields
  # (those move on their own) and not the chain head (it moves with every other write in the
  # tenant).
  defp sealed_digest(_invocation, _events, _files, [_ | _] = reasons), do: {:incomplete, reasons}

  defp sealed_digest(invocation, events, files, []) do
    case DigestKey.digest_key(invocation) do
      {:ok, key} ->
        {:ok,
         Digest.hmac_hex(key, %{
           "events" => Enum.map(events, &[&1.id, &1.hash]),
           "files" => if(is_list(files), do: Enum.map(files, &[&1.path, &1.digest]), else: [])
         })}

      {:error, _no_key} ->
        {:incomplete, [:no_key]}
    end
  end
end
