defmodule AshEnterpriseWeb.E2E.ApprovalStandingTest do
  @moduledoc """
  An approval its viewer may not decide, in the browser (issue #236): the only
  administrator asks to publish an agent version under the standard posture. Their
  approval link opens the approvals surface on that request with the reason they
  cannot decide it, that nobody can, and the way out; and "Requested by me" lists it
  with whom it waits on.
  """

  use AshBrowserTests.Case, async: true

  alias AshEnterprise.Execution
  alias AshEnterprise.Test.AssistantFixtures
  alias AshEnterprise.Test.Execution.NoteTaker
  alias AshEnterpriseWeb.E2E.Login

  test "the requester's link explains why they cannot act, and their list holds it",
       %{conn: conn} do
    ctx = AssistantFixtures.tenant!()
    opts = [actor: ctx.actor, tenant: ctx.tenant]
    draft = Execution.register_agent_from_code!(NoteTaker, opts)
    %{"invocation_id" => id} = Execution.request_agent_publish!(draft.id, opts)

    task =
      id
      |> Execution.get_invocation!(authorize?: false, tenant: ctx.tenant)
      |> Ash.load!(:approval_task, authorize?: false)
      |> Map.fetch!(:approval_task)

    conn
    |> Login.as(ctx)
    |> visit("/app/r/approvals/#{task.id}")
    |> assert_deep("ash-admin-alert-banner [role=alert]",
      text:
        "You asked for this. Under the standard posture another holder of the Administrator role decides it.",
      timeout: 15_000
    )
    |> assert_deep("ash-admin-alert-banner a[href='/app/roles']",
      text: "Give the Administrator role to someone else"
    )
    |> assert_deep(~s([data-a2ui-row-id="#{task.id}"]), text: "Waiting: nobody can decide it")
  end
end
