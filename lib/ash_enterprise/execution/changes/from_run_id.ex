defmodule AshEnterprise.Execution.Changes.FromRunId do
  @moduledoc """
  A row that records agent work takes its owner, and the erasure scope its content is sealed
  under, from the run it names (`run_id`). A row that names a run which does not exist, or
  one outside the tenant, is refused: nothing is sealed under a guessed scope.

  Unlike `AshEnterprise.Execution.Changes.FromRun`, which reads the run from the context the
  run's own `record_step` supplies, this reads the run by id. The workspace tools, the
  checkpoints and the gates are written by the host's tool layer, not by the run's loop.

  A row that has a `mission_id` and no run (a workspace is provisioned before its run starts)
  takes the mission's owner. A row that names neither is refused. A resource with no
  `erasure_scope_id` takes the owner only.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    run_id = Ash.Changeset.get_attribute(changeset, :run_id)
    mission_id = mission_id(changeset)

    cond do
      run_id -> from_run(changeset, run_id)
      mission_id -> from_mission(changeset, mission_id)
      true -> Ash.Changeset.add_error(changeset, field: :run_id, message: "is required")
    end
  end

  defp mission_id(changeset) do
    if Ash.Resource.Info.attribute(changeset.resource, :mission_id),
      do: Ash.Changeset.get_attribute(changeset, :mission_id)
  end

  defp from_mission(changeset, mission_id) do
    case Ash.get(AshEnterprise.Execution.Mission, mission_id,
           authorize?: false,
           tenant: changeset.tenant
         ) do
      {:ok, mission} ->
        Ash.Changeset.force_change_attribute(changeset, :owner_id, mission.owner_id)

      {:error, _} ->
        Ash.Changeset.add_error(changeset,
          field: :mission_id,
          message: "is not a mission of this tenant"
        )
    end
  end

  defp from_run(changeset, run_id) do
    case Ash.get(AshEnterprise.Execution.Run, run_id,
           authorize?: false,
           tenant: changeset.tenant
         ) do
      {:ok, run} ->
        changeset = Ash.Changeset.force_change_attribute(changeset, :owner_id, run.owner_id)

        if Ash.Resource.Info.attribute(changeset.resource, :erasure_scope_id),
          do:
            Ash.Changeset.force_change_attribute(
              changeset,
              :erasure_scope_id,
              run.erasure_scope_id
            ),
          else: changeset

      {:error, _} ->
        Ash.Changeset.add_error(changeset, field: :run_id, message: "is not a run of this tenant")
    end
  end

  @impl true
  def atomic(_changeset, _opts, _context), do: :ok
end
