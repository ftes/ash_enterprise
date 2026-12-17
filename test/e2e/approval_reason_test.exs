defmodule AshEnterpriseWeb.E2E.ApprovalReasonTest do
  @moduledoc """
  A request's reason on the approvals surface, in the browser (S1-115): the requester's
  own words, an agent's as often as a person's, are shown beside the task as text. A
  reason written as markup shows its tags as characters; none of it becomes an element.
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Execution
  alias AshEnterprise.Test.AssistantFixtures
  alias AshEnterprise.Test.Execution.NoteTaker
  alias AshEnterpriseWeb.E2E.Login

  @publish "AshEnterprise.Execution.AgentVersion.apply_publish"
  @reason ~s(<script>window.__reasonRan = true</script><b>bold</b><img src=x onerror="window.__reasonRan = true"> please publish)

  test "the reason reads as the text that was written, never as markup", %{conn: conn} do
    ctx = AssistantFixtures.tenant!()
    opts = [actor: ctx.actor, tenant: ctx.tenant]
    draft = Execution.register_agent_from_code!(NoteTaker, opts)

    row =
      Execution.invoke!(
        @publish,
        %{"id" => draft.id},
        %{key: "publish:#{draft.id}", reason: @reason},
        opts
      )

    assert row.reason == @reason

    task =
      row.id
      |> Execution.get_invocation!(authorize?: false, tenant: ctx.tenant)
      |> Ash.load!(:approval_task, authorize?: false)
      |> Map.fetch!(:approval_task)

    conn
    |> Login.as(ctx)
    |> visit("/app/r/approvals/#{task.id}")
    |> assert_deep("ash-admin-field-display", text: "Why it was asked", timeout: 15_000)
    |> assert_deep("dd.field-value", text: @reason)
    |> refute_deep("dd.field-value script")
    |> refute_deep("dd.field-value b")
    |> refute_deep("dd.field-value img")
  end
end
