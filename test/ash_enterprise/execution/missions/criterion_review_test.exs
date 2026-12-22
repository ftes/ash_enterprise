defmodule AshEnterprise.Execution.Missions.CriterionReviewTest do
  @moduledoc """
  A person's review of a mission's criterion (ADR 0099): what may be accepted, what may be
  waived and with what, who may do either, that each is an audited record, when a review lapses,
  and how the criteria are counted with it. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Missions
  import AshEnterprise.Test.Execution.Runs, only: [clinic!: 0, published!: 1, in_zone!: 0]

  require Ash.Query

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{CriterionReview, MissionCriterion}
  alias AshEnterprise.Execution.Missions.{Board, Reading, Words}
  alias AshEnterprise.Test.Execution.{Authority, Runs}

  setup do
    in_zone!()
    clinic = clinic!()
    version = published!(clinic)
    Authority.start_grant!(clinic.admin, clinic.admin, Runs.agent())

    # The administrator defines it and starts its run, so sees all its run rests on, and
    # reviews it; another administrator approves it.
    draft =
      mission!(clinic.admin, version, [criterion("a"), criterion("b"), judged("c"), judged("d")],
        goal: "SYNTHETIC: the note is kept",
        approve?: false
      )

    mission =
      Execution.approve_mission!(draft, Approval.shown_digest(draft),
        actor: clinic.approver.actor,
        tenant: clinic.tenant
      )

    run = judged!(clinic.admin, mission)

    %{
      clinic: clinic,
      approver: clinic.approver,
      reviewer: clinic.admin,
      nurse: clinic.nurse,
      mission: mission,
      run: run
    }
  end

  # "a" is met, "b" not met, "c" proposed for a person, "d" not measured: not known.
  defp judged!(admin, mission) do
    admin
    |> start!(mission)
    |> ended!(mission, %{"a" => "met", "b" => "not_met", "c" => "review"},
      status: :failed,
      error_code: "criteria_not_met"
    )
  end

  defp review(person, mission, criterion, decision, reason \\ nil) do
    Execution.review_criterion(
      %{mission_id: mission.id, criterion: criterion, decision: decision, reason: reason},
      actor: person.actor,
      tenant: person.tenant
    )
  end

  defp refusal({:error, error}) do
    error |> Ash.Error.to_error_class() |> Map.fetch!(:errors) |> Enum.map_join(" ", & &1.message)
  end

  defp rows(person, mission) do
    {:ok, board} = Board.one(mission.id, actor: person.actor, tenant: person.tenant)
    Map.new(board.criteria, &{&1.id, &1})
  end

  defp count(person, mission) do
    {:ok, board} = Board.one(mission.id, actor: person.actor, tenant: person.tenant)
    Reading.count(board.criteria)
  end

  defp reviews(mission, tenant) do
    CriterionReview
    |> Ash.Query.filter(mission_id == ^mission.id)
    |> Ash.read!(authorize?: false, tenant: tenant)
  end

  describe "accept" do
    test "a met criterion, stamped with what it was made on", ctx do
      assert {:ok, review} = review(ctx.reviewer, ctx.mission, "a", :accept)

      assert review.outcome == "met"
      assert review.criteria_lock == ctx.mission.criteria_lock
      assert review.criterion_version == 1
      assert review.run_id == ctx.run.id
      assert review.reviewed_by == %{"type" => "person", "id" => ctx.reviewer.user.id}

      assert %{counts_as: :met, review_holds?: true} = rows(ctx.reviewer, ctx.mission)["a"]
    end

    test "a proposed criterion, which then counts as met", ctx do
      before = count(ctx.reviewer, ctx.mission)
      assert {:ok, _review} = review(ctx.reviewer, ctx.mission, "c", :accept, "SYNTHETIC: seen")

      row = rows(ctx.reviewer, ctx.mission)["c"]
      assert row.state == :review
      assert row.counts_as == :met

      after_review = count(ctx.reviewer, ctx.mission)
      assert after_review.met == before.met + 1
      assert after_review.review == before.review - 1
    end

    test "of a criterion that is not known is refused, and writes nothing", ctx do
      assert {:error, _} = result = review(ctx.reviewer, ctx.mission, "d", :accept)
      assert refusal(result) =~ "it can only be waived, not accepted"
      assert reviews(ctx.mission, ctx.reviewer.tenant) == []
    end

    test "of a criterion that is not met is refused", ctx do
      assert {:error, _} = result = review(ctx.reviewer, ctx.mission, "b", :accept)
      assert refusal(result) =~ "is not met: it cannot be accepted"
    end
  end

  describe "waive" do
    test "a criterion that is not known, with a reason: it counts as waived, never as met", ctx do
      before = count(ctx.reviewer, ctx.mission)

      assert {:ok, review} =
               review(ctx.reviewer, ctx.mission, "d", :waive, "SYNTHETIC: cannot be measured")

      assert review.outcome == "unknown"
      assert review.reason == "SYNTHETIC: cannot be measured"

      row = rows(ctx.reviewer, ctx.mission)["d"]
      assert row.state == :unknown
      assert row.counts_as == :waived

      after_review = count(ctx.reviewer, ctx.mission)
      assert after_review.waived == 1
      assert after_review.met == before.met
      assert after_review.unknown == before.unknown - 1
      refute after_review.met == after_review.of
    end

    test "without a reason is refused", ctx do
      for reason <- [nil, "   "] do
        assert {:error, _} = result = review(ctx.reviewer, ctx.mission, "d", :waive, reason)
        assert refusal(result) =~ "a waiver needs a written reason"
      end

      assert reviews(ctx.mission, ctx.reviewer.tenant) == []
    end

    test "a criterion that is not met is refused", ctx do
      assert {:error, _} =
               result = review(ctx.reviewer, ctx.mission, "b", :waive, "SYNTHETIC: never mind")

      assert refusal(result) =~ "a waiver cannot be applied to not met"
    end
  end

  describe "who may review" do
    test "the person who approved the mission may not", ctx do
      assert {:error, _} = result = review(ctx.approver, ctx.mission, "a", :accept)
      assert refusal(result) =~ "the person who approved the mission may not review"
      assert reviews(ctx.mission, ctx.approver.tenant) == []
    end

    test "a person without the right to review may not", ctx do
      assert {:error, %Ash.Error.Forbidden{}} = review(ctx.nurse, ctx.mission, "a", :accept)
      assert reviews(ctx.mission, ctx.nurse.tenant) == []
    end

    test "a criterion is reviewed once while its review holds", ctx do
      assert {:ok, _review} = review(ctx.reviewer, ctx.mission, "a", :accept)
      assert {:error, _} = result = review(ctx.reviewer, ctx.mission, "a", :accept)
      assert refusal(result) =~ "is already reviewed"
    end

    test "the page offers a review to the one who may, and only what may be done", ctx do
      rows = criteria_rows(ctx.reviewer, ctx.mission)

      assert %{acceptable: true, waivable: false} = rows["a"]
      assert %{acceptable: false, waivable: false} = rows["b"]
      assert %{acceptable: true, waivable: false} = rows["c"]
      assert %{acceptable: false, waivable: true} = rows["d"]

      for person <- [ctx.approver, ctx.nurse],
          row <- Map.values(criteria_rows(person, ctx.mission)) do
        refute row.acceptable
        refute row.waivable
      end
    end
  end

  test "a review is an audited record, by the person who made it", ctx do
    {:ok, review} =
      review(ctx.reviewer, ctx.mission, "d", :waive, "SYNTHETIC: cannot be measured")

    assert [event] =
             EventLog
             |> Ash.Query.filter(record_id == ^review.id)
             |> Ash.read!(authorize?: false)

    assert event.action == :review
    assert event.user_id == ctx.reviewer.user.id
  end

  describe "a review lapses" do
    test "when a later run is judged, and stands while it is not", ctx do
      {:ok, _review} = review(ctx.reviewer, ctx.mission, "a", :accept)
      {:ok, _review} = review(ctx.reviewer, ctx.mission, "d", :waive, "SYNTHETIC: not measured")

      # A later run that has no verdict yet changes nothing.
      later = start!(ctx.reviewer, ctx.mission)
      assert %{review_holds?: true, counts_as: :waived} = rows(ctx.reviewer, ctx.mission)["d"]

      # Once it is judged, both are out of date and count for nothing.
      ended!(later, ctx.mission, %{"a" => "met", "b" => "not_met", "c" => "review"})
      rows = rows(ctx.reviewer, ctx.mission)

      assert %{review_holds?: false, counts_as: :met, state: :met} = rows["a"]
      assert %{review_holds?: false, counts_as: :unknown} = rows["d"]
      assert count(ctx.reviewer, ctx.mission).waived == 0

      assert Words.reviewed(rows["d"].review, false, "someone") =~ "Out of date"

      # And it may be reviewed again.
      assert {:ok, _review} = review(ctx.reviewer, ctx.mission, "a", :accept)
    end

    test "when the criteria lock or the criterion's version changes", ctx do
      {:ok, _review} = review(ctx.reviewer, ctx.mission, "a", :accept)

      {:ok, board} =
        Board.one(ctx.mission.id, actor: ctx.reviewer.actor, tenant: ctx.reviewer.tenant)

      relocked = %{ctx.mission | criteria_lock: "SYNTHETIC: another lock"}

      reversioned = %{
        ctx.mission
        | criteria: Enum.map(ctx.mission.criteria, &Map.put(&1, "version", 2))
      }

      for mission <- [relocked, reversioned] do
        [row] =
          mission
          |> Reading.criteria(board.seen, board.reviews)
          |> Enum.filter(&(&1.id == "a"))

        # Out of date: it counts as what the check now says, and the review for nothing.
        refute row.review_holds?
        assert row.state == :stale
        assert row.counts_as == :stale
      end
    end
  end

  test "the counts are said apart", ctx do
    {:ok, _review} = review(ctx.reviewer, ctx.mission, "c", :accept)
    {:ok, _review} = review(ctx.reviewer, ctx.mission, "d", :waive, "SYNTHETIC: not measured")

    {:ok, board} =
      Board.one(ctx.mission.id, actor: ctx.reviewer.actor, tenant: ctx.reviewer.tenant)

    assert Words.count(board.criteria) == "2 of 4 criteria met, 1 not met, 1 waived"
  end

  test "a person accepts and waives from the criterion's row", ctx do
    as = [actor: ctx.reviewer.actor, tenant: ctx.reviewer.tenant]

    assert :ok =
             MissionCriterion
             |> Ash.ActionInput.for_action(:accept, %{record_id: "#{ctx.mission.id}/0"}, as)
             |> Ash.run_action()

    assert {:error, _} =
             MissionCriterion
             |> Ash.ActionInput.for_action(:waive, %{record_id: "#{ctx.mission.id}/3"}, as)
             |> Ash.run_action()

    assert :ok =
             MissionCriterion
             |> Ash.ActionInput.for_action(
               :waive,
               %{record_id: "#{ctx.mission.id}/3", reason: "SYNTHETIC: not measured"},
               as
             )
             |> Ash.run_action()

    assert ctx.mission |> reviews(ctx.reviewer.tenant) |> Enum.map(& &1.criterion) |> Enum.sort() ==
             ["a", "d"]
  end

  defp criteria_rows(person, mission) do
    MissionCriterion
    |> Ash.Query.filter(mission_id == ^mission.id)
    |> Ash.read!(actor: person.actor, tenant: person.tenant)
    |> Map.new(&{&1.criterion, &1})
  end
end
