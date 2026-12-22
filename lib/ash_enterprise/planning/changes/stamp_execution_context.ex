defmodule AshEnterprise.Planning.Changes.StampExecutionContext do
  @moduledoc """
  Records the execution context a planning row's write ran in on its audit event, as
  `metadata.execution_context` (ADR 0080), beside what
  `AshEnterprise.Platform.Changes.StampCorrelation` put there.

  The context comes from the row's `world`, which no action accepts as input where it is
  copied: `:operational` is `:live` and `:scenario` is `:scenario`. A run carries it from
  `request` through `prepare`, `start` and `record_result`; a candidate copies it from its
  run at `propose`; a check result has no world of its own, so with `from: :candidate` it
  reads the world its candidate copied from the run.

  It is stamped in a `before_action`, after any copy has run, so the event of `propose`
  (and of `record`) carries the run's context too. A row whose world cannot be read is
  stamped with nothing, which reads as not recorded — never as live.
  """

  use Ash.Resource.Change

  @contexts %{operational: :live, scenario: :scenario}

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.before_action(changeset, &stamp(&1, opts, context))
  end

  defp stamp(changeset, opts, context) do
    with {:ok, world} <- world(changeset, opts, context),
         {:ok, execution_context} <- Map.fetch(@contexts, world) do
      metadata =
        changeset.context
        |> Map.get(:ash_events_metadata, %{})
        |> normalize()
        |> Map.put("execution_context", Atom.to_string(execution_context))

      Ash.Changeset.set_context(changeset, %{
        execution_context: execution_context,
        ash_events_metadata: metadata
      })
    else
      _missing_or_unknown_world -> changeset
    end
  end

  defp world(changeset, opts, context) do
    if Keyword.get(opts, :from) == :candidate do
      candidate_world(changeset, context)
    else
      {:ok, Ash.Changeset.get_attribute(changeset, :world)}
    end
  end

  # A check result reads the world its candidate copied from its run at propose.
  defp candidate_world(changeset, _context) do
    with candidate_id when is_binary(candidate_id) <-
           Ash.Changeset.get_attribute(changeset, :candidate_id),
         {:ok, %{world: world}} <-
           Ash.get(
             AshEnterprise.Planning.Candidate,
             candidate_id,
             authorize?: false,
             tenant: changeset.tenant
           ) do
      {:ok, world}
    else
      _no_world -> :error
    end
  end

  defp normalize(map) when is_map(map), do: map
  defp normalize(_other), do: %{}

  @impl true
  def temporal_safe?(_opts), do: true
end
