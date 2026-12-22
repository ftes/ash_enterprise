defmodule AshEnterprise.Lineage.Transport do
  @moduledoc """
  The host's OpenLineage transport: every platform resource's, and the one
  `AshOpenLineage.emit/2`/`fail/3` use (`config :ash_open_lineage, :transport`).

  Each RunEvent goes to two places:

    1. `AshEnterprise.Lineage.Store`, which keeps it for the Lineage app. The
       store buffers off the caller's path (`:buffered`, the default), so a
       write pays one message send for its lineage, not a database round
       trip. The event's execution context travels with it as host metadata, so
       the stored run says which context it ran in (ADR 0080).
    2. An OpenLineage HTTP backend (Marquez, DataHub), **only** when
       `config :ash_open_lineage, :http_base_url` is set **and** the event is
       not known to be non-live. A `:scenario`, `:eval` or `:shadow` event is
       never posted: outside `:live` nothing reaches outside the application
       (ADR 0080, decision 5). The POST runs under the platform's
       `Task.Supervisor`: 440 landed rows must not cost 440 sequential round
       trips inside a tap run, and a failed POST is logged and dropped — the
       audit log, not the catalogue, is the record of consequence.

  ## Where the execution context comes from

  The emitter states it in the transport's host metadata, as
  `:execution_context` (a context atom or its name); else it is read from the
  event's `ashEnterpriseExecutionContext` run facet. The transport puts the
  facet on the event before storing or posting it, so a live event that reaches
  the catalogue carries its context too.

  An event with no context is an old path that has not adopted the stamp: it is
  posted as before (live work is what emits lineage), and stored unlabelled.
  A supplied context that is not one of the four is never assumed live and is
  not posted — an unreadable value means unknown, and unknown is not a pass.

  The host metadata `send/2` receives (the write's tenant, and for a sync the
  linked account) decides which tenant's run the event belongs to. It is
  never written into the event and never sent to the backend.

  Never raises: a lineage failure must not take a write down with it.
  """

  @behaviour AshOpenLineage.Transport

  import Kernel, except: [send: 2]

  require Logger

  @facet "ashEnterpriseExecutionContext"
  @producer "https://github.com/lukegalea/ash_enterprise"
  @facet_schema_url "https://openlineage.io/spec/2-0-2/OpenLineage.json#/$defs/BaseFacet"

  @impl true
  def send(event), do: send(event, %{})

  @impl true
  def send(event, meta) do
    context = context(event, meta)
    event = put_facet(event, context)

    store(event, meta, context)

    if post?(context) and Application.get_env(:ash_open_lineage, :http_base_url) do
      Task.Supervisor.start_child(AshEnterprise.TaskSupervisor, fn -> post(event) end)
    end

    :ok
  end

  defp store(event, meta, context) do
    meta =
      case context do
        {:ok, execution_context} -> Map.put(meta, :execution_context, execution_context)
        _missing_or_invalid -> Map.delete(meta, :execution_context)
      end

    AshEnterprise.Lineage.Store.record(event, meta)
  rescue
    exception ->
      Logger.warning(
        "AshEnterprise.Lineage: the store dropped an event: #{inspect(exception.__struct__)}"
      )
  end

  # `{:ok, context}` when the event states one; `:absent` when nothing supplies
  # one; `:invalid` when something does but it is not a context.
  defp context(event, meta) do
    case supplied_meta(meta) do
      :absent -> supplied(facet_context(event))
      supplied -> supplied
    end
  end

  defp supplied_meta(%{} = meta) when is_map_key(meta, :execution_context),
    do: cast_or_status(meta[:execution_context])

  defp supplied_meta(_meta), do: :absent

  defp supplied(nil), do: :absent
  defp supplied(value), do: cast_or_status(value)

  defp cast_or_status(nil), do: :absent

  defp cast_or_status(value) do
    case AshBpmn.ExecutionContext.cast(value) do
      {:ok, context} -> {:ok, context}
      {:error, _problem} -> :invalid
    end
  end

  defp facet_context(event), do: get_in(event, ["run", "facets", @facet, "context"])

  defp put_facet(event, {:ok, context}) do
    put_in(event, ["run", "facets", @facet], %{
      "_producer" => @producer,
      "_schemaURL" => @facet_schema_url,
      "context" => Atom.to_string(context)
    })
  end

  defp put_facet(event, _missing_or_invalid), do: event

  # Only live work is posted. An unlabelled event keeps the pre-ADR-0080
  # behaviour (a live path that has not adopted the stamp); an invalid one is
  # never assumed live.
  defp post?({:ok, :live}), do: true
  defp post?({:ok, _non_live}), do: false
  defp post?(:absent), do: true
  defp post?(:invalid), do: false

  defp post(event) do
    case deliver(event) do
      :ok ->
        :ok

      {:error, error} ->
        Logger.warning("AshOpenLineage: transport dropped event: #{inspect(error)}")
    end
  end

  defp deliver(event) do
    case poster() do
      nil -> AshOpenLineage.Transport.Req.send(event)
      fun when is_function(fun, 1) -> fun.(event)
      module -> module.send(event)
    end
  end

  # The catalogue client. A test replaces it, by module or by function, to count what
  # would have left.
  defp poster,
    do:
      :ash_enterprise
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:poster)
end
