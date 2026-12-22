defmodule AshEnterpriseWeb.A2ui.ApprovalsBulkTest do
  @moduledoc """
  The approvals page with a long queue (JRN-104): the tasks waiting on the reader are
  grouped by step, each group with its count and its newest task first, and the reader
  decides many at once — every task through the same `HumanTask` action as them, with
  the one comment recorded on each, a task they may not decide refused and reported
  while the rest go through. A requester withdraws many of their waiting requests at
  once through the recovery surface's cancel, which their grants decide.

  Driven through ash_a2ui's handler as the people who click it.
  """

  use AshEnterprise.DataCase, async: true

  require Ash.Query

  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Intervention
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.Authority
  alias AshEnterpriseWeb.A2ui.ApprovalsUI

  @approved "AshEnterprise.Test.Execution.ClinicNote.record_approved"
  @signed_off "AshEnterprise.Test.Execution.ClinicNote.record_signed_off"
  @lead_role "Clinic lead"

  setup do
    admin = DailyFixtures.tenant!()
    nurse = Authority.note_keeper!(admin, :basic)
    lead = DailyFixtures.member!(admin, @lead_role, [])
    %{admin: admin, nurse: nurse, lead: lead}
  end

  defp unique, do: System.unique_integer([:positive])

  # A fresh actor: candidacy is precomputed when the context is built.
  defp fresh(person), do: %{person | actor: DailyFixtures.actor(person.user)}

  defp request!(person, target) do
    {:ok, row} =
      Execution.invoke(
        target,
        %{"title" => "Note #{unique()}"},
        %{key: "jrn104:#{unique()}"},
        actor: person.actor,
        tenant: person.tenant
      )

    assert row.status == :awaiting_approval
    Ash.load!(row, :approval_task, authorize?: false).approval_task
  end

  defp reload(task),
    do: Ash.get!(HumanTask, task.id, tenant: task.organization_id, authorize?: false)

  defp records(person) do
    %{"updateDataModel" => %{"value" => value}} =
      AshA2ui.Info.build_data_model(ApprovalsUI, actor: person.actor, tenant: person.tenant)

    value
  end

  # The groups of the decision table: runtime name => rows.
  defp groups(value) do
    for {"table_" <> _ = name, rows} when is_list(rows) <- value["records"],
        into: %{},
        do: {name, rows}
  end

  defp group_for(value, step) do
    {name, _rows} =
      Enum.find(groups(value), fn {_name, rows} -> Enum.any?(rows, &(&1["name"] == step)) end)

    name
  end

  defp call(person, name, context) do
    AshA2ui.ActionHandler.handle(
      ApprovalsUI,
      AshEnterprise.A2uiMessage.ash_action(ApprovalsUI, name, context),
      actor: person.actor,
      tenant: person.tenant
    )
  end

  defp value_at(messages, path) do
    Enum.find_value(messages, fn
      %{"updateDataModel" => %{"path" => ^path, "value" => value}} -> value
      _other -> nil
    end)
  end

  defp feedback(messages), do: value_at(messages, "/ui/feedback")

  defp selected(rows), do: Enum.map(rows, &Map.put(&1, "_selected", true))

  describe "the decision table" do
    test "groups the reader's tasks by step, with each group's count, newest first", ctx do
      approved = for _ <- 1..3, do: request!(ctx.nurse, @approved)
      signed_off = for _ <- 1..2, do: request!(ctx.nurse, @signed_off)
      value = records(fresh(ctx.lead))

      approved_group = group_for(value, "Approve ClinicNote.record_approved")
      signed_off_group = group_for(value, "Approve ClinicNote.record_signed_off")

      assert map_size(groups(value)) == 2
      assert value["_lane_total_" <> approved_group] == "3"
      assert value["_lane_total_" <> signed_off_group] == "2"

      assert Enum.map(value["records"][approved_group], & &1["id"]) ==
               approved |> Enum.reverse() |> Enum.map(& &1.id)

      assert Enum.map(value["records"][signed_off_group], & &1["id"]) ==
               signed_off |> Enum.reverse() |> Enum.map(& &1.id)

      # The requester decides none of them, so has no group at all.
      assert groups(records(fresh(ctx.nurse))) == %{}
    end

    test "a bulk approval decides every selected task with the one comment; " <>
           "one the reader may not decide is refused and reported, the rest proceed",
         ctx do
      approved = for _ <- 1..3, do: request!(ctx.nurse, @approved)
      [other] = for _ <- 1..1, do: request!(ctx.nurse, @signed_off)
      # The lead's own request: four eyes keeps them from deciding it.
      own = request!(ctx.lead, @approved)
      lead = fresh(ctx.lead)

      value = records(lead)
      group = group_for(value, "Approve ClinicNote.record_approved")
      rows = value["records"][group]
      assert length(rows) == 3
      refute Enum.any?(rows, &(&1["id"] == own.id))

      # The selection also names their own request and a task of another group.
      forged = [%{"id" => own.id, "_selected" => true}, %{"id" => other.id, "_selected" => true}]

      assert {:ok, opened} =
               call(lead, "prompt", %{"action" => "approve", "component" => group, "bulk" => true})

      assert value_at(opened, "/prompt/values/approve") == %{"comment" => ""}

      assert {:ok, messages} =
               call(lead, "bulk_invoke", %{
                 "action" => "approve",
                 "component" => group,
                 "records" => selected(rows) ++ forged,
                 "values" => %{"comment" => "Checked the batch against the ward list."}
               })

      for task <- approved do
        done = reload(task)
        assert {done.status, done.outcome} == {:completed, "approved"}
        assert done.comment == "Checked the batch against the ward list."
        assert done.decided_by_id == ctx.lead.user.id
      end

      assert reload(own).status == :open
      assert reload(other).status == :open

      assert %{"ok" => 3, "refused" => 2, "failed" => 0} =
               value_at(messages, "/bulk/#{group}/result")

      assert feedback(messages)["message"] == "Approve: 3 of 5 selected records done; 2 refused."
    end

    test "fifty waiting tasks of one kind are cleared in a few clicks", ctx do
      for _ <- 1..50, do: request!(ctx.nurse, @approved)
      lead = fresh(ctx.lead)
      group = lead |> records() |> group_for("Approve ClinicNote.record_approved")

      # Each round is three clicks: Select page, Approve, Confirm.
      rounds =
        Enum.reduce_while(1..10, 0, fn round, _rounds ->
          assert {:ok, picked} =
                   call(lead, "bulk_select", %{
                     "component" => group,
                     "selected" => true,
                     "records" => []
                   })

          case value_at(picked, "/records/#{group}") do
            rows when rows in [nil, []] ->
              {:halt, round - 1}

            rows ->
              assert {:ok, _messages} =
                       call(lead, "bulk_invoke", %{
                         "action" => "approve",
                         "component" => group,
                         "records" => rows,
                         "values" => %{"comment" => "Batch approved."}
                       })

              {:cont, round}
          end
        end)

      assert rounds <= 2
      assert lead |> records() |> groups() == %{}

      left =
        HumanTask
        |> Ash.Query.filter(status in [:open, :claimed])
        |> Ash.count!(tenant: ctx.admin.tenant, authorize?: false)

      assert left == 0
    end
  end

  describe "Requested by me" do
    test "a requester withdraws many waiting requests at once, with one reason", ctx do
      tasks = for _ <- 1..3, do: request!(ctx.admin, @approved)
      admin = fresh(ctx.admin)

      rows = records(admin)["records"]["requested_by_me"]
      assert Enum.sort(Enum.map(rows, & &1["id"])) == Enum.sort(Enum.map(tasks, & &1.id))

      assert {:ok, messages} =
               call(admin, "bulk_invoke", %{
                 "action" => "cancel_request",
                 "component" => "requested_by_me",
                 "records" => selected(rows),
                 "values" => %{"reason" => "Asked for the wrong ward."}
               })

      assert %{"ok" => 3} = value_at(messages, "/bulk/requested_by_me/result")

      for task <- tasks do
        row =
          Execution.get_invocation!(task.subject_id,
            authorize?: false,
            tenant: task.organization_id
          )

        assert row.status == :cancelled
      end

      acts =
        Intervention
        |> Ash.Query.filter(act == :cancel)
        |> Ash.read!(tenant: ctx.admin.tenant, authorize?: false)

      assert Enum.sort(Enum.map(acts, & &1.invocation_id)) ==
               Enum.sort(Enum.map(tasks, & &1.subject_id))

      assert Enum.all?(
               acts,
               &(&1.reason == "Asked for the wrong ward." and &1.owner_id == ctx.admin.user.id)
             )

      assert records(admin)["records"]["requested_by_me"] == []
    end

    test "a requester whose grants do not reach cancel is refused, and nothing is cancelled",
         ctx do
      tasks = for _ <- 1..2, do: request!(ctx.nurse, @approved)
      nurse = fresh(ctx.nurse)
      rows = records(nurse)["records"]["requested_by_me"]
      assert length(rows) == 2

      assert {:error, messages} =
               call(nurse, "bulk_invoke", %{
                 "action" => "cancel_request",
                 "component" => "requested_by_me",
                 "records" => selected(rows),
                 "values" => %{"reason" => "Not needed."}
               })

      assert %{"ok" => 0} = result = value_at(messages, "/bulk/requested_by_me/result")
      assert result["refused"] + result["failed"] == 2
      assert length(result["errors"]) == 2

      for task <- tasks do
        row =
          Execution.get_invocation!(task.subject_id,
            authorize?: false,
            tenant: task.organization_id
          )

        assert row.status == :awaiting_approval
      end
    end

    test "nobody withdraws a request that is not theirs", ctx do
      task = request!(ctx.nurse, @approved)
      lead = fresh(ctx.lead)

      assert {:error, _} =
               HumanTask
               |> Ash.ActionInput.for_action(
                 :cancel_request,
                 %{record_id: task.id, reason: "Not mine."},
                 actor: lead.actor,
                 tenant: lead.tenant
               )
               |> Ash.run_action()

      row =
        Execution.get_invocation!(task.subject_id,
          authorize?: false,
          tenant: task.organization_id
        )

      assert row.status == :awaiting_approval
    end
  end
end
