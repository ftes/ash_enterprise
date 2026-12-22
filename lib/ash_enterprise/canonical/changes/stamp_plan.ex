defmodule AshEnterprise.Canonical.Changes.StampPlan do
  @moduledoc """
  Records on a task whether its schedule came from an applied plan (ADR 0062, ADR 0078).

      change AshEnterprise.Canonical.Changes.StampPlan, on: [:update], where: action_is([:schedule, :unschedule])

  A plan's apply (`AshEnterprise.Planning.PersonalWeek`) writes each task through
  `schedule_mine`/`unschedule_mine` with the stamp in the changeset's context under
  `:planning_apply`: the candidate, the digest of the snapshot it was planned from, and the
  execution context. The stamp is set on `planning_candidate_id`, `planning_snapshot_digest`
  and `planning_execution_context`, and on the write's audit event as metadata. A schedule
  written without one (by hand) clears all three: the schedule no longer comes from a plan.

  The context is code-level only: no API, form or tool input reaches it.
  """

  use Ash.Resource.Change

  @contexts [:live, :scenario]

  @impl true
  def change(changeset, _opts, _context) do
    case changeset.context[:planning_apply] do
      %{candidate_id: id, snapshot_digest: digest, execution_context: context}
      when is_binary(id) and is_binary(digest) and context in @contexts ->
        changeset
        |> set(id, digest, context)
        |> audit(%{
          "execution_context" => Atom.to_string(context),
          "planning_candidate_id" => id,
          "planning_snapshot_digest" => digest
        })

      _ ->
        set(changeset, nil, nil, nil)
    end
  end

  @impl true
  def atomic(changeset, opts, context), do: {:ok, change(changeset, opts, context)}

  @impl true
  def temporal_safe?(_opts), do: true

  defp set(changeset, id, digest, context) do
    changeset
    |> Ash.Changeset.force_change_attribute(:planning_candidate_id, id)
    |> Ash.Changeset.force_change_attribute(:planning_snapshot_digest, digest)
    |> Ash.Changeset.force_change_attribute(:planning_execution_context, context)
  end

  defp audit(changeset, stamp) do
    metadata =
      changeset.context
      |> Map.get(:ash_events_metadata, %{})
      |> Map.merge(stamp)

    Ash.Changeset.set_context(changeset, %{ash_events_metadata: metadata})
  end
end
