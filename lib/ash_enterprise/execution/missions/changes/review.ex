defmodule AshEnterprise.Execution.Missions.Changes.Review do
  @moduledoc """
  `CriterionReview.review`: before the review is written, its mission is locked, the criterion
  is read as the reviewer reads it (`AshEnterprise.Execution.Missions.Board`), and the review is
  checked by `AshAgent.Mission.Review.check/4`: a person, an approved mission they did not
  approve, a criterion of it, an outcome that decision may be taken on, a written reason for a
  waiver, and no review of it that still holds. On success the outcome, the criteria lock, the
  criterion's version, the judged run and the reviewer are stamped on the row.

  The judged run is the mission's newest run where it has a verdict. While the newest run has
  none, it is nil and the reviews already made stand; once it is judged, those made on another
  run lapse.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshAgent.Mission.Review
  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Execution.{Identity, Mission}
  alias AshEnterprise.Execution.Missions.{Board, Reading}

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, &review(&1, context.actor))
  end

  defp review(changeset, actor) do
    tenant = changeset.tenant
    mission_id = Ash.Changeset.get_attribute(changeset, :mission_id)
    criterion = Ash.Changeset.get_attribute(changeset, :criterion)

    with %Mission{} = mission <- mission_id && lock(mission_id, tenant),
         {:ok, board} <- Board.one(mission_id, actor: actor, tenant: tenant) do
      outcome = outcome(board, criterion)
      run_id = Reading.judged_run_id(board.seen)
      by = by(actor)

      review = %{
        "criterion" => criterion,
        "decision" => to_string(Ash.Changeset.get_attribute(changeset, :decision)),
        "reason" => Ash.Changeset.get_attribute(changeset, :reason),
        "by" => by
      }

      reviews = Enum.filter(board.reviews, &(&1.criterion == criterion))

      case Review.check(review, mission, outcome, reviews: reviews, run_id: run_id) do
        :ok ->
          stamp(changeset, mission, criterion, outcome, run_id, by)

        {:refused, reason} ->
          Ash.Changeset.add_error(changeset, field: :criterion, message: reason)
      end
    else
      _not_there_for_the_reviewer ->
        Ash.Changeset.add_error(changeset,
          field: :mission_id,
          message: "no such mission in this tenant"
        )
    end
  end

  defp lock(id, tenant) do
    Mission
    |> Ash.Query.filter(id == ^id)
    |> LockOrder.lock_rows(:for_update, tenant)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end

  # What the check came to, not what a review made of it: a review is taken on the check.
  defp outcome(board, criterion) do
    case Enum.find(board.criteria, &(&1.id == criterion)) do
      nil -> "unknown"
      row -> Atom.to_string(row.state)
    end
  end

  # Nil for anyone who is not a person, which the check refuses.
  defp by(actor) do
    case Identity.principal_for(actor, %{}) do
      {:ok, %{type: :person} = principal} -> AshAgent.Digest.canonical(principal)
      _not_a_person -> nil
    end
  end

  defp stamp(changeset, mission, criterion, outcome, run_id, by) do
    binding = Review.binding(mission, criterion, outcome: outcome, run_id: run_id)

    changeset
    |> Ash.Changeset.force_change_attribute(:outcome, binding["outcome"])
    |> Ash.Changeset.force_change_attribute(:criteria_lock, binding["criteria_lock"])
    |> Ash.Changeset.force_change_attribute(:criterion_version, binding["criterion_version"])
    |> Ash.Changeset.force_change_attribute(:run_id, binding["run_id"])
    |> Ash.Changeset.force_change_attribute(:reviewed_by, by)
  end
end
