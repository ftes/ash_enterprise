defmodule AshEnterpriseWeb.ProposalsLiveTest do
  @moduledoc """
  The proposals above the tasks on `/app/approvals`
  (`AshEnterpriseWeb.A2ui.ProposalsUI`): there with the flag, and nothing of them without it.
  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Flags
  alias AshEnterprise.SystemOne.LawProposal
  alias AshEnterprise.Test.DailyFixtures

  @path "/app/approvals"

  setup do
    admin = DailyFixtures.tenant!()

    Ash.Seed.seed!(
      LawProposal,
      %{
        organization_id: admin.tenant,
        law_id: "synthetic-7",
        detector: %{"pattern" => "x"},
        detector_digest: "sha256:d",
        corpus_digest: "sha256:c",
        proposer: "synthetic",
        search_seed: 1
      },
      tenant: admin.tenant
    )

    %{admin: admin}
  end

  defp flag!(admin, state),
    do:
      Flags.set_flag!("ont_proposals", %{state: state}, actor: admin.actor, tenant: admin.tenant)

  defp sign_in(person) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp surface(view, id) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    Enum.find_value(messages, fn
      %{"createSurface" => %{"surfaceId" => ^id} = surface} -> surface
      _other -> nil
    end) || surface(view, id)
  end

  test "with the flag, the page lists them above its tasks", ctx do
    flag!(ctx.admin, :on)
    {:ok, view, _html} = live(sign_in(ctx.admin), @path)
    assert has_element?(view, "#ash-a2ui-surface")
    # First: the tasks' own surface ends in a panel that is empty until one is chosen.
    assert has_element?(
             view,
             "div:has(#daily-extra) ~ div:has(#ash-a2ui-surface), div:has(#daily-extra) ~ #ash-a2ui-surface"
           )

    surface = surface(view, "proposals")
    assert [%{"title" => title}] = surface["dataModel"]["records"]
    assert title =~ "synthetic-7"
    # Read only: nothing on it runs an action.
    drawn = inspect(surface["components"], limit: :infinity)

    for action <- ~w(invoke bulk_invoke submit_form start_create),
        do: refute(drawn =~ inspect(action))

    # The tasks keep working beside it.
    context = %{"component" => "requested_by_me", "query" => %{}}
    render_hook(view, "a2ui:message", A2uiMessage.ash_action("approvals", "query", context))
    assert has_element?(view, "#daily-extra")
  end

  test "its sentences are in the language of the page", ctx do
    flag!(ctx.admin, :on)
    conn = ctx.admin |> sign_in() |> Plug.Conn.put_req_header("accept-language", "fr")
    {:ok, view, _html} = live(conn, @path)
    surface = surface(view, "proposals")

    assert [%{"title" => "Un détecteur pour la règle synthetic-7"}] =
             surface["dataModel"]["records"]
  end

  test "without it, the page is the one it was and answers nothing about them", ctx do
    {:ok, view, _html} = live(sign_in(ctx.admin), @path)
    assert surface(view, "approvals")
    refute has_element?(view, "#daily-extra")

    context = %{"component" => "table", "query" => %{}}
    render_hook(view, "a2ui:message", A2uiMessage.ash_action("proposals", "query", context))
    refute_push_event(view, "a2ui:messages", %{messages: [%{"createSurface" => _} | _]}, 300)
    refute render(view) =~ "synthetic-7"
  end
end
