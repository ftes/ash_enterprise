defmodule AshEnterpriseWeb.OrganizationRefreshTest do
  @moduledoc """
  An open page refreshes when its own organization writes, and not when another one does
  (`AshEnterprise.Surfaces.topics/2`). Every page with a live mark is asked both, with a real
  write through the action that makes it. SYNTHETIC data only.

  "Not" is proven without waiting: what a page's process receives is traced. The write sends its
  broadcast before it returns, from the test's process; the trace records it only once the page
  takes it into its mailbox, which a busy page does later. A call from the test's process is
  answered after that (two processes' messages arrive in order), and then
  `:erlang.trace_delivered/1` says the trace is complete.
  """

  # Serial: a test subscribes to the global `*:created` PubSub topics and refutes any other
  # broadcast, which every other test that creates a task or record sends there.
  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.DailyFixtures
  import Phoenix.LiveViewTest

  alias AshEnterprise.Accounts.ProjectedUser
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.{Flags, Repo, Surfaces}
  alias AshEnterprise.Ledger.UserAnnouncer
  alias AshEnterprise.Legacy.Estate
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias Phoenix.Socket.Broadcast

  @pages %{
    today: "/app/today",
    action_items: "/app/action-items",
    directory: "/app/directory",
    legacy_users: "/app/legacy-users"
  }

  test "every page with a live mark is asked here" do
    assert @pages ==
             for(s <- Surfaces.all(), Surfaces.live?(s), into: %{}, do: {s.key, s.path})
  end

  for {key, path} <- @pages do
    test "#{path} hears its own organization and no other" do
      {own, other, write} = scenario(unquote(key))
      assert_heard_by_own(own, other, unquote(path), write)
    end
  end

  # The legacy estate is one organization, and a row gone from it is announced with its id only.
  test "/app/legacy-users hears that a legacy row was deleted" do
    {own, _other, _write} = scenario(:legacy_users)
    view = open(own, "/app/legacy-users")

    UserAnnouncer.announce([%{id: 1, operation: "delete", primary_key: %{"id" => legacy_id()}}])

    assert [_one] = heard(view)
    assert_refreshed(view)
  end

  describe "the pages that follow the same records" do
    setup do
      [own, other] = [tenant!(), tenant!()]
      %{own: own, other: other, write: fn -> capture!(own) end}
    end

    test "the launcher", %{own: own, other: other, write: write} do
      [own, other] = for person <- [own, other], do: open(person, "/app")
      write.()
      assert [_one] = heard(own)
      assert heard(other) == []
    end

    test "Explore", %{own: own, other: other, write: write} do
      for ctx <- [own, other], do: turn_on!(ctx, "ont_explore")
      assert_heard_by_own(own, other, "/app/explore?type=#{inspect(Task)}", write)
    end

    test "a record's page", %{own: own, other: other, write: write} do
      [mine, theirs] =
        for ctx <- [own, other] do
          turn_on!(ctx, "ont_record_page")
          open(ctx, "/app/r/action_items/#{capture!(ctx).id}")
        end

      heard(mine)
      write.()
      assert [_one] = heard(mine)
      assert heard(theirs) == []
      assert_refreshed(mine)
    end

    test "a surface the helper shows" do
      {own, other, write} = scenario(:legacy_users)

      [mine, theirs] =
        for person <- [own, other] do
          view = open(person, "/agent", false)
          view |> element("#open-legacy_users") |> render_click()
          assert_push_event(view, "a2ui:messages", %{messages: _surface})
          trace(view)
        end

      write.()
      assert [_one] = heard(mine)
      assert heard(theirs) == []
      assert_refreshed(mine)
    end
  end

  test "a viewer with no organization hears every one" do
    for topic <- Surfaces.topics(Task, nil),
        do: Phoenix.PubSub.subscribe(AshEnterprise.PubSub, topic)

    for ctx <- [tenant!(), tenant!()] do
      %{id: id} = capture!(ctx)
      assert_received %Broadcast{payload: %{data: %{id: ^id}}}
      refute_received %Broadcast{}
    end
  end

  # --- the records ---------------------------------------------------------------

  # `{someone of the organization that writes, someone of another, the write}`
  defp scenario(:today) do
    own = tenant!()
    {own, tenant!(), fn -> brief!(own) end}
  end

  defp scenario(:action_items) do
    own = tenant!()
    {own, tenant!(), fn -> capture!(own) end}
  end

  defp scenario(:directory) do
    {Seeder.seed_legacy_estate(), tenant!(),
     fn ->
       ProjectedUser.project!(
         %{id: Ash.UUID.generate(), legacy_id: 900_001, full_name: "Synthetic Person"},
         actor: SystemActor.projection(),
         tenant: Estate.organization_id()
       )
     end}
  end

  defp scenario(:legacy_users) do
    own = Seeder.seed_legacy_estate()
    event = %{id: 1, operation: "update", primary_key: %{"id" => legacy_id()}}
    {own, tenant!(), fn -> UserAnnouncer.announce([event]) end}
  end

  defp legacy_id do
    %{rows: [[id]]} =
      Repo.query!("SELECT id FROM legacy.users WHERE deleted_at IS NULL ORDER BY id LIMIT 1")

    id
  end

  defp capture!(ctx),
    do: Task.capture!("SYNTHETIC item", %{}, actor: ctx.actor, tenant: ctx.tenant)

  defp turn_on!(ctx, flag),
    do: Flags.set_flag!(flag, %{state: :on}, actor: ctx.actor, tenant: ctx.tenant)

  # --- the pages -----------------------------------------------------------------

  defp assert_heard_by_own(own, other, path, write) do
    [mine, theirs] = for person <- [own, other], do: open(person, path)
    write.()

    assert [_at_least_one | _] = heard(mine)
    assert heard(theirs) == []
    assert_refreshed(mine)
  end

  defp open(person, path, trace? \\ true) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    {:ok, view, _html} =
      build_conn()
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.put_session("user_token", token)
      |> live(path)

    render_async(view, 5_000)
    if trace?, do: trace(view), else: view
  end

  defp trace(view) do
    :erlang.trace(view.pid, true, [:receive])
    view
  end

  # The broadcasts `view` has received since it was last asked. `:sys.get_state/1` first: a
  # page still handling what came before (the launcher's three reads answer just after
  # `render_async/2`) has not yet taken the broadcast in, so nothing is traced to deliver.
  defp heard(%{pid: pid}) do
    _ = :sys.get_state(pid)
    ref = :erlang.trace_delivered(pid)
    assert_receive {:trace_delivered, ^pid, ^ref}, 5_000
    received(pid, [])
  end

  defp received(pid, broadcasts) do
    receive do
      {:trace, ^pid, :receive, %Broadcast{} = broadcast} ->
        received(pid, [broadcast | broadcasts])
    after
      0 -> Enum.reverse(broadcasts)
    end
  end

  # A refresh writes what the server owns, path by path, and never the whole data model.
  defp assert_refreshed(view) do
    assert_push_event(
      view,
      "a2ui:messages",
      %{messages: [%{"updateDataModel" => _} | _] = messages},
      5_000
    )

    paths = for %{"updateDataModel" => %{"path" => path}} <- messages, do: path
    assert length(paths) == length(messages)
    refute "/" in paths
  end
end
