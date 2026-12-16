defmodule AshEnterpriseWeb.ApprovalsSubjectUnreadableTest do
  @moduledoc """
  A task whose process is about a record that can no longer be read is not decided. The
  engine answers `AshBpmn.SubjectUnreadable` (a process whose `subject_type` names a module
  that was renamed or removed is one); the person who presses Approve reads, in words, that
  nothing was decided, without the record's type or id, and the task stays open for when
  the record can be read again.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, brief!: 1]

  require Ash.Query

  alias AshEnterprise.Bpmn.{HumanTask, Outcomes}

  @gone "Elixir.AshEnterprise.NoLongerHere"

  setup do
    ctx = tenant!()
    brief = brief!(ctx)

    task =
      HumanTask
      |> Ash.Query.filter(status == :open)
      |> Ash.read!(authorize?: false, tenant: ctx.tenant)
      |> Enum.find(&(instance_subject(&1, ctx) == brief.id))

    # The process is about a resource this application no longer has.
    {1, _} =
      AshEnterprise.Repo.update_all(
        from(i in "bpmn_instances", where: i.id == type(^task.instance_id, :binary_id)),
        set: [subject_type: @gone]
      )

    %{ctx: ctx, task: task}
  end

  defp instance_subject(task, ctx) do
    AshEnterprise.Bpmn.Instance
    |> Ash.Query.filter(id == ^task.instance_id)
    |> Ash.read_one!(authorize?: false, tenant: ctx.tenant)
    |> Map.get(:subject_id)
  end

  defp still_open?(task, ctx) do
    HumanTask
    |> Ash.Query.filter(id == ^task.id)
    |> Ash.read_one!(authorize?: false, tenant: ctx.tenant)
    |> Map.get(:status) == :open
  end

  test "Approve answers in words and decides nothing", %{ctx: ctx, task: task} do
    assert {:error, %Ash.Error.Invalid{} = error} =
             HumanTask
             |> Ash.ActionInput.for_action(:approve, %{record_id: task.id},
               actor: ctx.actor,
               tenant: ctx.tenant
             )
             |> Ash.run_action()

    message = Exception.message(error)
    assert message =~ Outcomes.subject_unreadable()
    refute message =~ "NoLongerHere"
    assert still_open?(task, ctx)
  end

  test "the Approvals page says so where the button was pressed", %{
    conn: conn,
    ctx: ctx,
    task: task
  } do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(ctx.user)

    conn =
      conn
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.put_session("user_token", token)

    {:ok, view, _html} = live(conn, "/app/approvals")
    assert_push_event(view, "a2ui:messages", %{messages: _}, 5_000)

    render_hook(
      view,
      "a2ui:message",
      AshEnterprise.A2uiMessage.ash_action(
        "approvals",
        "invoke",
        %{"action" => "approve", "recordId" => task.id},
        source: "data_grid"
      )
    )

    shown = feedback!(view)
    assert inspect(shown) =~ Outcomes.subject_unreadable()
    refute inspect(shown) =~ "NoLongerHere"
    # The page is still there to read it.
    assert render(view) =~ "approvals"
    assert still_open?(task, ctx)
  end

  # The `/ui/feedback` value the action's pushed messages carry.
  defp feedback!(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    Enum.find_value(messages, fn
      %{"updateDataModel" => %{"path" => "/ui/feedback", "value" => value}} -> value
      _other -> nil
    end) || feedback!(view)
  end
end
