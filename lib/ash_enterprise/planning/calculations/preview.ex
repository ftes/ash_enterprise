defmodule AshEnterprise.Planning.Calculations.Preview do
  @moduledoc """
  What applying a candidate would write now, counted for the reviewer (ADR 0082): the
  package's pure preview (`AshPlanning.Loop.preview/2`), read as the viewer, through the
  model's `edits/3`. It writes nothing and calls no action.

      calculate :preview_status, :atom, {Preview, part: :status}
      calculate :preview_schedules, :integer, {Preview, part: :schedules}
      calculate :preview_unschedules, :integer, {Preview, part: :unschedules}

  `:status` says whether there is a preview, and why not when there is none:

    * `:ready`: the preview ran; the counts are the tasks it would place and the tasks it
      would take off the calendar. Zero is a count, never a missing preview.
    * `:stale`: a source moved since the snapshot; the apply would be refused.
    * `:decided`: the candidate was rejected, applied or superseded; nothing to preview.
    * `:no_preview`: the model declares no preview.
    * `:erased`: the plan was sealed under a scope that has been shredded.
    * `:unreadable`: the plan or its sources could not be read.
    * `:scenario`: the plan is a scenario's, which is never applied (ADR 0080). Nothing is
      read: a count of live tasks would be a live figure in the middle of a what-if.

  The counts are nil unless the status is `:ready`.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Planning.{PersonalWeek, SnapshotBuilder}

  @parts [:status, :schedules, :unschedules]

  @impl true
  def init(opts) do
    if opts[:part] in @parts,
      do: {:ok, opts},
      else: {:error, "part must be one of #{inspect(@parts)}"}
  end

  @impl true
  def load(_query, _opts, _context), do: [:run_id, :disposition, :world]

  @impl true
  def calculate(records, opts, context) do
    Enum.map(records, &(&1 |> preview(context) |> part(opts[:part])))
  end

  @doc "The preview of one candidate as `{status, counts}`, read as `context`'s actor."
  @spec preview(struct(), map()) :: {atom(), map() | nil}
  def preview(%{world: :scenario}, _context), do: {:scenario, nil}

  def preview(candidate, context) do
    tenant = context.tenant

    candidate
    |> AshPlanning.Loop.preview(
      models: [PersonalWeek],
      actor: context.actor,
      tenant: tenant,
      unseal: &SnapshotBuilder.unseal(&1, &2, tenant)
    )
    |> outcome()
  end

  defp outcome({:ok, %AshPlanning.EditSet{edits: edits}}) do
    counts = Enum.frequencies_by(edits, & &1.action)

    {:ready,
     %{schedules: Map.get(counts, "schedule", 0), unschedules: Map.get(counts, "unschedule", 0)}}
  end

  defp outcome({:error, {:drift, _entries}}), do: {:stale, nil}
  defp outcome({:error, :decided}), do: {:decided, nil}
  defp outcome({:error, :no_preview}), do: {:no_preview, nil}
  defp outcome({:error, :shredded}), do: {:erased, nil}
  defp outcome({:error, _other}), do: {:unreadable, nil}

  defp part({status, _counts}, :status), do: status
  defp part({:ready, counts}, :schedules), do: counts.schedules
  defp part({:ready, counts}, :unschedules), do: counts.unschedules
  defp part(_outcome, _part), do: nil
end
