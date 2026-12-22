defmodule AshEnterpriseWeb.ShowcaseFileReviewerTest do
  @moduledoc """
  The demo's agent that delegates (`AshEnterprise.Credentialing.FileReviewer`), asked on the
  tour page and seen in the execution explorer by a builder: a reader of its own reads the documents and
  reports, or runs out of its share of the budget and is shown as that. Recorded turns, no
  model and no key.
  """

  use AshEnterpriseWeb.ConnCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  # The clinic's demo data ingests its licence documents into the evidence store.
  @moduletag evidence: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3, make_builder!: 2]
  use AshEnterpriseWeb.LiveSettled

  require Ash.Query

  alias AshEnterprise.Credentialing.{DemoData, FileReviewer, LicenceReader}
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Explorer, Run}
  alias AshEnterprise.Security.{ActorContext, AgentStartGrant}
  alias AshEnterprise.Showcase.Credentialing, as: Tour

  setup do
    admin = tenant!(builder?: true)
    clinic = DemoData.populate(admin.tenant)
    %{admin: admin, tenant: admin.tenant, clinic: clinic, conn: sign_in(clinic.coordinator)}
  end

  defp sign_in(user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp drain!(rounds \\ 20)
  defp drain!(0), do: flunk("the runs did not come to rest")

  defp drain!(rounds) do
    steps = Oban.drain_queue(queue: :agent_runs, with_recursion: true)
    calls = Oban.drain_queue(queue: :execution, with_recursion: true)

    if steps.success + steps.failure + calls.success + calls.failure > 0,
      do: drain!(rounds - 1),
      else: :ok
  end

  # Asks for a review of the credential numbered `number` on the tour, and drives it to its
  # end: `{the reviewer's run, the reader's}`.
  defp reviewed!(%{conn: conn, clinic: clinic, tenant: tenant}, number) do
    credential = Enum.find(clinic.credentials, &(&1.number == number))
    {:ok, view, _html} = live(conn, ~p"/app/showcase/credentialing")
    view |> element("#review-#{credential.id}") |> render_click()
    assert render(view) =~ "a licence reader of its own"
    drain!()

    runs = Ash.read!(Run, authorize?: false, tenant: tenant, load: [:output])
    reviewer = Enum.find(runs, &(&1.agent_key == FileReviewer.key()))
    {reviewer, Enum.find(runs, &(&1.parent_run_id == reviewer.id))}
  end

  defp explorer!(conn, run) do
    ref = "run:#{run.id}"
    {:ok, view, _html} = live(conn, ~p"/app/explorer?#{%{root: ref, selected: ref}}")
    view
  end

  test "its reader reads the file and reports, and each run leads to the other", ctx do
    {reviewer, reader} = reviewed!(ctx, "DEMO-PT-0001")

    assert {reviewer.status, reader.status} == {:completed, :completed}
    assert reader.agent_key == LicenceReader.key()

    assert {reader.subject_type, reader.subject_id} ==
             {reviewer.subject_type, reviewer.subject_id}

    assert reader.erasure_scope_id == reviewer.erasure_scope_id
    assert reviewer.budget_spent > reader.budget_spent

    assert %{"value" => %{"claims" => [%{"handles" => ["run:" <> _]} | _]}} = reader.output
    assert %{"value" => answer} = reviewer.output
    assert answer =~ "valid until 2028-06-30"

    view = explorer!(sign_in(ctx.admin.user), reviewer)
    related = "#related-run-#{reader.id}"
    assert has_element?(view, "#detail-child-runs #{related}[data-outcome=succeeded]")
    refute has_element?(view, "#detail-parent-run")

    view |> element("#{related} a") |> render_click()
    assert_patch(view)
    assert has_element?(view, "#detail-parent-run #related-run-#{reviewer.id}")
    refute has_element?(view, "#detail-child-runs")
  end

  test "a reader that runs out of its share is shown as that, and the answer says so", ctx do
    {reviewer, reader} = reviewed!(ctx, "DEMO-OT-0003")

    assert {reader.status, reader.failure_class} == {:failed, :budget}
    assert Explorer.outcome(reader) == :exhausted
    assert reviewer.status == :completed
    assert %{"value" => answer} = reviewer.output
    assert answer =~ "was not read to the end"

    # The tour says why too.
    {:ok, tour, _html} = live(ctx.conn, ~p"/app/showcase/credentialing")
    assert has_element?(tour, "#all-readings-#{reader.id}", "budget · #{reader.error_code}")
    refute has_element?(tour, "#budget-#{reader.id}")

    view = explorer!(sign_in(ctx.admin.user), reviewer)
    related = "#detail-child-runs #related-run-#{reader.id}"
    assert has_element?(view, related <> "[data-outcome=exhausted]", "Ran out of budget or time")

    # The call that started it did not succeed either.
    [call] =
      Execution.list_invocations!(
        query: [filter: [run_id: reviewer.id]],
        authorize?: false,
        tenant: ctx.tenant
      )

    assert call.status == :failed
    assert has_element?(view, "#timeline [data-ref='invocation:#{call.id}']")
  end

  test "a reviewer whose reader never started says so, whatever the file would have said", ctx do
    key = LicenceReader.key()

    id = ctx.clinic.coordinator.id

    AgentStartGrant
    |> Ash.Query.filter(agent_key == ^key and principal_id == ^id)
    |> Ash.read!(authorize?: false, tenant: ctx.tenant)
    |> Enum.each(&Ash.destroy!(&1, authorize?: false, tenant: ctx.tenant))

    {reviewer, reader} = reviewed!(ctx, "DEMO-PT-0001")
    assert reader == nil
    assert %{status: :completed, output: %{"value" => answer}} = reviewer
    assert answer =~ "was not read"
    refute answer =~ "valid until"

    # The tour lists the review itself, so one that started no reader is seen too.
    {:ok, view, _html} = live(ctx.conn, ~p"/app/showcase/credentialing")
    assert has_element?(view, "#all-reviews-#{reviewer.id}")
  end

  test "a person who may not read the other run is told that, and not whose it is", ctx do
    {reviewer, reader} = reviewed!(ctx, "DEMO-PT-0001")
    stranger = member!(ctx.admin, "Stranger", [])
    make_builder!(stranger.user, ctx.tenant)
    opts = [actor: stranger.actor, tenant: ctx.tenant]
    assert Explorer.detail("run:#{reader.id}", opts) == :unreadable
    assert Explorer.detail("run:#{reviewer.id}", opts) == :unreadable

    # A run that started another person's: the list holds what the viewer may read.
    set_owner(reviewer, stranger.user.id)
    assert {:ok, %{children: []}} = Explorer.detail("run:#{reviewer.id}", opts)
    set_owner(reviewer, reviewer.owner_id)

    # A reader whose parent is another person's.
    set_owner(reader, stranger.user.id)
    assert {:ok, %{parent: :unreadable}} = Explorer.detail("run:#{reader.id}", opts)
    view = explorer!(sign_in(stranger.user), reader)
    assert has_element?(view, "#detail-parent-run", "You may not read it.")
    refute render(view) =~ reviewer.id
  end

  test "someone who may not see the licence number cannot have it reviewed", ctx do
    kenji = hd(ctx.clinic.committee)
    viewer = ActorContext.attach(kenji, ActorContext.build(kenji, tenant: ctx.tenant))
    credential = Enum.find(ctx.clinic.credentials, &(&1.number == "DEMO-PT-0001"))
    assert {:error, %Ash.Error.Forbidden{}} = Tour.start_review(credential.id, viewer)

    assert Run
           |> Ash.Query.filter(agent_key == ^FileReviewer.key())
           |> Ash.read!(authorize?: false, tenant: ctx.tenant) == []
  end

  defp set_owner(run, user_id) do
    import Ecto.Query, only: [from: 2]
    owner = Ecto.UUID.dump!(user_id)

    {1, _} =
      AshEnterprise.Repo.update_all(
        from(r in "exec_agent_runs", where: r.id == type(^run.id, Ecto.UUID)),
        set: [owner_id: owner, owning_user_id: owner]
      )
  end
end
