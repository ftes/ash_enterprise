defmodule AshEnterprise.Execution.Missions.ReviewCriterion do
  @moduledoc """
  `MissionCriterion.accept` and `waive`: the criterion the row id names
  (`"<mission id>/<position>"`) is looked up on the mission as the person asking may read it,
  and an `AshEnterprise.Execution.CriterionReview` is written as that person. That write is
  where the right to review and every rule are checked (ADR 0099); a refusal comes back as it
  is, so the page shows it.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Execution
  alias AshEnterprise.Security.ActorContext

  @impl true
  def run(input, opts, context) do
    actor = context.actor
    as = [actor: actor, tenant: context.tenant || ActorContext.tenant(actor)]

    with {:ok, mission_id, position} <- address(input.arguments.record_id),
         {:ok, mission} <- Execution.get_mission(mission_id, as),
         %{"id" => criterion} <- Enum.at(mission.criteria || [], position),
         {:ok, _review} <-
           Execution.review_criterion(
             %{
               mission_id: mission.id,
               criterion: to_string(criterion),
               decision: Keyword.fetch!(opts, :decision),
               reason: input.arguments[:reason]
             },
             as
           ) do
      :ok
    else
      {:error, error} -> {:error, error}
      _no_such_criterion -> {:error, "no such criterion"}
    end
  end

  defp address(record_id) do
    with [mission_id, position] <- String.split(record_id, "/", parts: 2),
         {position, ""} <- Integer.parse(position),
         {:ok, mission_id} <- Ecto.UUID.cast(mission_id) do
      {:ok, mission_id, position}
    else
      _not_a_criterion -> {:error, "no such criterion"}
    end
  end
end
