defmodule AshEnterprise.Platform.Changes.StampModeExecutionContext do
  @moduledoc """
  Stamps the execution context a row's own `mode` names onto the write's audit event
  (ADR 0080), for bookkeeping rows written outside a process step: an agent run or an
  invocation, whose `mode` is `:live | :shadow | :eval`, and a quality suite run, whose
  `mode` maps `:offline -> :eval`, `:shadow -> :shadow`, `:adhoc -> :eval`.

  The mode is the row's, not the caller's: no action accepts a context, so a caller cannot
  make a row more live than its mode. It is read eagerly while the changeset is built, and
  again in a `before_action` on creates only — an agent run's tool call has its `mode` set
  by the fragment's request change, and the host change may run before it. Updates are
  eager-only on purpose: a `before_action` hook would make an otherwise atomic update
  non-atomic, and an update reads its mode from the row it has. Both write
  `execution_context` into the action context (where
  `AshEnterprise.Platform.Changes.StampCorrelation` reads it) and into
  `ash_events_metadata` (so the event is right even when the platform change ran first).

  Options:

    * `:attribute` — the attribute holding the mode; `:mode` by default.
    * `:mapping` — how the row's mode maps to one of the four contexts.
  """

  use Ash.Resource.Change

  @default_mapping %{live: :live, eval: :eval, shadow: :shadow}

  @impl true
  def change(changeset, opts, _context) do
    attribute = Keyword.get(opts, :attribute, :mode)
    mapping = Keyword.get(opts, :mapping, @default_mapping)

    changeset = stamp(changeset, attribute, mapping)

    if changeset.action_type == :create,
      do: Ash.Changeset.before_action(changeset, &stamp(&1, attribute, mapping)),
      else: changeset
  end

  defp stamp(changeset, attribute, mapping) do
    with value when not is_nil(value) <- Ash.Changeset.get_attribute(changeset, attribute),
         {:ok, context} <- AshBpmn.ExecutionContext.cast(Map.get(mapping, value, value)) do
      metadata =
        changeset.context
        |> Map.get(:ash_events_metadata, %{})
        |> normalize()
        |> Map.put("execution_context", Atom.to_string(context))

      Ash.Changeset.set_context(changeset, %{
        execution_context: context,
        ash_events_metadata: metadata
      })
    else
      _missing_or_not_a_context -> changeset
    end
  end

  defp normalize(map) when is_map(map), do: map
  defp normalize(_other), do: %{}

  @impl true
  def temporal_safe?(_opts), do: true
end
