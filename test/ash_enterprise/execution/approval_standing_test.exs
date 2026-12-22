defmodule AshEnterprise.Execution.ApprovalStandingTest do
  @moduledoc """
  An approval a person may not decide says why, and the person who asked for it can
  find it (issue #236): `AshEnterprise.Execution.Approval.standing/3`, the words the
  approvals surface shows for it, the requester's `requested_by_me` list and the read
  grant behind it (`AshEnterprise.Security.Checks.RequestedApproval`).

  Each case is checked against the doors too: the standing explains and never
  decides, so whoever it says may not decide is refused by `HumanTask.approve`.
  """

  use AshEnterprise.DataCase, async: true

  require Ash.Query

  alias AshEnterprise.Accounts.Organization
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security
  alias AshEnterprise.Test.{AssistantFixtures, DailyFixtures}
  alias AshEnterprise.Test.Execution.{Authority, NoteTaker}
  alias AshEnterpriseWeb.A2ui.ApprovalsUI

  @record "AshEnterprise.Test.Execution.ClinicNote.record_approved"
  @lead_role "Clinic lead"

  defp opts(%{actor: actor, tenant: tenant}), do: [actor: actor, tenant: tenant]
  defp unique, do: System.unique_integer([:positive])

  defp task!(row), do: Ash.load!(row, :approval_task, authorize?: false).approval_task

  defp standing!(row, person),
    do: Approval.standing(reload(row), task!(row), person.user.id)

  defp reload(row),
    do: Execution.get_invocation!(row.id, authorize?: false, tenant: row.organization_id)

  # The task as `person` reads it, with the words the surface shows them.
  defp words!(row, person) do
    HumanTask
    |> Ash.get!(task!(row).id, opts(person))
    |> Ash.load!(
      [:standing_note, :standing_status, :standing_blocked, :standing_link, :standing_link_label],
      opts(person)
    )
  end

  defp decide(row, person) do
    HumanTask
    |> Ash.ActionInput.for_action(:approve, %{record_id: task!(row).id}, opts(person))
    |> Ash.run_action()
  end

  defp requested_by_me(person) do
    HumanTask
    |> Ash.Query.for_read(:requested_by_me, %{}, opts(person))
    |> Ash.read!()
    |> Enum.map(& &1.id)
  end

  # A fresh actor: candidacy is precomputed when the context is built.
  defp fresh(person), do: %{person | actor: DailyFixtures.actor(person.user)}

  defp set_posture!(ctx, posture) do
    Organization
    |> Ash.get!(ctx.tenant, authorize?: false)
    |> Ash.Changeset.for_update(:set_approval_posture, %{approval_posture: posture},
      actor: ctx.actor,
      tenant: ctx.tenant
    )
    |> Ash.update!()
  end

  # The only administrator asks to publish an agent version (four eyes, the
  # Administrator role).
  defp publish_requested!(ctx) do
    draft = Execution.register_agent_from_code!(NoteTaker, opts(ctx))
    %{"invocation_id" => id} = Execution.request_agent_publish!(draft.id, opts(ctx))
    Execution.get_invocation!(id, authorize?: false, tenant: ctx.tenant)
  end

  describe "the requester under :standard, the organization's only administrator" do
    setup do
      ctx = AssistantFixtures.tenant!()
      %{ctx: ctx, row: publish_requested!(ctx)}
    end

    test "is told they asked for it, that nobody can decide it, and what would unblock it",
         %{ctx: ctx, row: row} do
      assert %{
               decide?: false,
               reason: :requester,
               nobody?: true,
               requester?: true,
               posture: :standard,
               role: "Administrator"
             } = standing!(row, ctx)

      task = words!(row, ctx)
      assert task.standing_blocked

      assert task.standing_note =~
               "You asked for this. Under the standard posture another holder of the Administrator role decides it."

      assert task.standing_note =~ "Nobody can decide it now."
      assert task.standing_note =~ "cancel this request and ask again"
      assert task.standing_status == "Waiting: nobody can decide it"
      # An administrator: the Roles surface, where they give the role to someone else.
      assert task.standing_link == "/app/roles"
      assert task.standing_link_label == "Give the Administrator role to someone else"

      # The door agrees.
      assert {:error, _not_a_candidate} = decide(row, ctx)
    end

    test "finds their own waiting request, which the decision table leaves out",
         %{ctx: ctx, row: row} do
      assert requested_by_me(ctx) == [task!(row).id]

      awaiting =
        HumanTask
        |> Ash.Query.for_read(:awaiting_me, %{}, opts(ctx))
        |> Ash.read!()

      assert awaiting == []
    end

    test "with another administrator, it waits on them, and they may decide it", %{ctx: ctx} do
      approver = AssistantFixtures.colleague!(ctx, admin?: true)
      row = publish_requested!(ctx)

      assert %{decide?: false, reason: :requester, nobody?: false} = standing!(row, ctx)
      requester = words!(row, ctx)
      refute requester.standing_note =~ "Nobody can decide it"
      assert requester.standing_status == "Waiting for a holder of the Administrator role"
      assert requester.standing_link == nil

      assert %{decide?: true, reason: nil} = standing!(row, approver)
      decider = words!(row, approver)
      refute decider.standing_blocked
      assert decider.standing_note == nil
      assert decider.standing_status == "You may decide it"
      assert {:ok, _} = decide(row, approver)
    end
  end

  describe "the posture changing while the request waits" do
    setup do
      %{ctx: AssistantFixtures.tenant!()}
    end

    test "lowered to :small_team, the request keeps the approvers it opened with", %{ctx: ctx} do
      row = publish_requested!(ctx)
      set_posture!(ctx, :small_team)

      # The rule in force now names the requester; the task, opened under
      # :standard, does not. The door refuses them as the standing says.
      assert Approval.approver_holds?(reload(row), ctx.user.id)
      assert %{decide?: false, reason: :posture_changed, nobody?: true} = standing!(row, ctx)

      note = words!(row, ctx).standing_note
      assert note =~ "The approval posture changed after this was asked for."
      assert note =~ "a request keeps the approvers it was opened with"
      assert {:error, _not_a_candidate} = decide(row, fresh(ctx))
    end

    test "raised to :standard, a requester the task names may no longer decide it",
         %{ctx: ctx} do
      set_posture!(ctx, :small_team)
      row = publish_requested!(ctx)
      assert %{decide?: true} = standing!(row, ctx)

      set_posture!(ctx, :standard)

      assert %{decide?: false, reason: :requester, posture: :standard, nobody?: true} =
               standing!(row, ctx)

      assert words!(row, fresh(ctx)).standing_note =~ "Under the standard posture"
    end
  end

  describe "a member's request, decided by another role" do
    setup do
      admin = DailyFixtures.tenant!()
      nurse = Authority.note_keeper!(admin, :basic)
      lead = DailyFixtures.member!(admin, @lead_role, [])
      bystander = DailyFixtures.member!(admin, "Porter #{unique()}", [])

      {:ok, row} =
        Execution.invoke(
          @record,
          %{"title" => "Ask the lab #{unique()}"},
          %{key: "r:#{unique()}"},
          actor: nurse.actor,
          tenant: nurse.tenant
        )

      assert row.status == :awaiting_approval

      %{
        admin: admin,
        nurse: fresh(nurse),
        lead: fresh(lead),
        bystander: fresh(bystander),
        row: row
      }
    end

    test "the requester finds it and reads why it waits", %{nurse: nurse, row: row} do
      assert requested_by_me(nurse) == [task!(row).id]

      assert %{reason: :requester, role: @lead_role, nobody?: false} = standing!(row, nurse)

      task = words!(row, nurse)

      assert task.standing_note ==
               "You asked for this. Under the standard posture another holder of the Clinic lead role decides it."

      assert task.standing_status == "Waiting for a holder of the Clinic lead role"
      assert {:error, _} = decide(row, nurse)
    end

    test "a reader who does not hold the approver role is told so", %{admin: admin, row: row} do
      # An administrator reads every task, and holds no Clinic lead role.
      assert %{decide?: false, reason: :not_candidate} = standing!(row, admin)

      assert words!(row, admin).standing_note ==
               "You do not hold the Clinic lead role, which decides this."

      assert {:error, _} = decide(row, admin)
    end

    test "the approver may decide it, and sees nothing in the way", %{lead: lead, row: row} do
      assert %{decide?: true, reason: nil} = standing!(row, lead)
      refute words!(row, lead).standing_blocked
    end

    test "the requester reads it while it waits, not once it is decided",
         %{nurse: nurse, lead: lead, row: row} do
      id = task!(row).id
      assert {:ok, _} = Ash.get(HumanTask, id, opts(nurse))

      assert {:ok, _} = decide(row, lead)

      assert requested_by_me(nurse) == []
      assert {:error, %Ash.Error.Invalid{}} = Ash.get(HumanTask, id, opts(nurse))
    end

    test "nobody else reads it: the grant is the requester's alone, and reads only",
         %{bystander: bystander, nurse: nurse, row: row} do
      assert requested_by_me(bystander) == []

      assert {:error, %Ash.Error.Invalid{}} =
               Ash.get(HumanTask, task!(row).id, opts(bystander))

      # Reading it decides nothing: the requester's grant reaches no act.
      assert {:error, _} = decide(row, nurse)
    end

    test "once no candidate is left, it says so and what would unblock it",
         %{admin: admin, nurse: nurse, lead: lead, row: row} do
      revoke_role!(lead, @lead_role)

      assert %{nobody?: true, reason: :requester} = standing!(row, nurse)

      requester = words!(row, nurse)
      assert requester.standing_note =~ "Nobody can decide it now."
      assert requester.standing_note =~ "Once another person holds the Clinic lead role"
      assert requester.standing_status == "Waiting: nobody can decide it"
      # The nurse may not assign roles: their way out is to cancel and ask again.
      assert requester.standing_link == "/app/recovery/#{row.id}"
      assert requester.standing_link_label == "Cancel this request"

      reader = words!(row, admin)
      assert reader.standing_note =~ "You do not hold the Clinic lead role"
      assert reader.standing_note =~ "Nobody can decide it now."
      assert reader.standing_link == "/app/roles"
    end
  end

  describe "on the approvals surface" do
    setup do
      ctx = AssistantFixtures.tenant!()
      %{ctx: ctx, row: publish_requested!(ctx)}
    end

    test "the selected approval carries the reason, and the requester's list holds it",
         %{ctx: ctx, row: row} do
      id = task!(row).id
      surface = [actor: ctx.actor, tenant: ctx.tenant]
      state = AshA2ui.Info.context_state_for(ApprovalsUI, %{"task" => id}, surface)

      %{"updateDataModel" => %{"value" => value}} =
        AshA2ui.Info.build_data_model(ApprovalsUI, Keyword.put(surface, :context_state, state))

      detail = value["detail"]["task"]
      assert detail["standing_blocked"] == true
      assert detail["standing_note"] =~ "You asked for this."
      assert detail["standing_link"] == "/app/roles"

      assert [%{"id" => ^id, "standing_status" => "Waiting: nobody can decide it"}] =
               value["records"]["requested_by_me"]
    end
  end

  defp revoke_role!(person, role_name) do
    user_id = person.user.id

    Security.UserRole
    |> Ash.Query.filter(user_id == ^user_id and role.name == ^role_name)
    |> Ash.read!(authorize?: false, tenant: person.tenant)
    |> Enum.each(&Ash.destroy!(&1, actor: SystemActor.seed(), tenant: person.tenant))
  end
end
