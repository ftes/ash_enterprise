defmodule AshEnterpriseWeb.AttentionLiveTest do
  @moduledoc """
  The attention badge in the context band (`AshEnterpriseWeb.AttentionBadge`) and the list
  behind it (`/app/attention`), as a person sees them: what they say while nothing is known,
  what they never say, and what the badge costs a page.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.AttentionFixtures
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias AshEnterprise.Execution.{Approval, Resolution}
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterpriseWeb.AttentionBadge

  @event [:ash_enterprise, :repo, :query]

  setup do
    admin = tenant!()
    %{admin: admin, member: member!(admin, "Nurse #{System.unique_integer([:positive])}", [])}
  end

  defp sign_in(conn, who) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(who.user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp open(conn, who, path) do
    {:ok, view, html} = live(sign_in(conn, who), path)
    render_async(view, 5_000)
    {view, html}
  end

  defp badge(view), do: view |> element("#context-attention") |> render()
  defp words(attention), do: render_component(&AttentionBadge.badge/1, attention: attention)

  defp state(html) do
    [state] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#context-attention")
      |> LazyHTML.attribute("data-attention")

    state
  end

  defp summary(changes),
    do:
      Map.merge(
        %{worst: nil, count: 0, more?: false, unread?: false, read_at: DateTime.utc_now()},
        Map.new(changes)
      )

  describe "the badge, before it knows and when it cannot" do
    test "says it is checking, and not that nothing waits" do
      html = words(:checking)
      assert state(html) == "checking"
      assert html =~ "checking"
      refute html =~ "nothing waiting"
    end

    test "a read that fails is not known, and not that nothing waits" do
      for attention <- [:unknown, summary(worst: :critical, unread?: true)] do
        html = words(attention)
        assert state(html) == "unknown"
        assert html =~ "not known"
        refute html =~ "nothing waiting"
      end
    end

    test "a read that dies is not known, and another read's answer is left to the page" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, page: %{attention: :checking}}
      }

      assert {:halt, %{assigns: %{page: %{attention: :unknown}}}} =
               AttentionBadge.answered(:attention_badge, {:exit, :killed}, socket)

      assert {:cont, ^socket} = AttentionBadge.answered(:rows, {:ok, []}, socket)
    end

    test "what could be read is counted, and that it is not all is said" do
      html = words(summary(worst: :critical, count: 3, unread?: true))
      assert state(html) == "critical"
      assert html =~ "Critical, at least 3"
      refute html =~ "in all"
      assert html =~ "Not everything could be read."
    end

    test "a bounded count says it is one" do
      html = words(summary(worst: :warning, count: 100, more?: true))
      assert html =~ "Warning, more than 100"
      refute html =~ "in all"
    end

    test "a broken source reaches every page as not known", %{conn: conn, admin: admin} do
      break!("ash_compliance_findings")

      capture_log(fn ->
        {view, _html} = open(conn, admin, "/app/teams")
        assert state(badge(view)) == "unknown"
      end)
    end
  end

  describe "the badge, to whom" do
    test "is on every page, the same for someone a source refuses as if it were empty", %{
      conn: conn,
      admin: admin,
      member: member
    } do
      for path <- ~w(/app /app/today /app/calendar /app/attention) do
        {view, html} = open(conn, member, path)

        assert html
               |> LazyHTML.from_document()
               |> LazyHTML.query("#context-attention")
               |> Enum.any?()

        assert state(badge(view)) == "none", path
      end

      finding!(admin.tenant, :noncompliant, :critical)

      {view, _html} = open(conn, member, "/app/teams")
      assert state(badge(view)) == "none"
      assert badge(view) =~ "nothing waiting"

      {view, _html} = open(conn, admin, "/app/teams")
      assert state(badge(view)) == "critical"
      assert badge(view) =~ "Critical, 1 in all"
    end
  end

  describe "what the badge costs a page" do
    # Measured in the process that reads it, so the page's own queries are not in it.
    test "one query a source, and none for a source whose door is closed", ctx do
      for _ <- 1..30, do: task!(ctx.admin, Approval.key())
      for _ <- 1..30, do: finding!(ctx.admin.tenant, :noncompliant, :high)
      for _ <- 1..30, do: waiting_run!(ctx.admin, :budget)

      assert queries(fn -> AshEnterprise.Attention.summary!(as(ctx.admin)) end) == 3
      assert queries(fn -> AshEnterprise.Attention.summary!(as(ctx.member)) end) == 2
    end
  end

  defp as(who), do: [actor: who.actor, tenant: who.tenant]

  defp queries(fun) do
    test = self()
    ref = make_ref()

    :telemetry.attach(
      {__MODULE__, ref},
      @event,
      fn _event, _measure, %{query: sql}, _config ->
        if self() == test and not String.starts_with?(sql, ["begin", "commit", "savepoint"]),
          do: send(test, {ref, sql})
      end,
      nil
    )

    fun.()
    :telemetry.detach({__MODULE__, ref})
    drain(ref, 0)
  end

  defp drain(ref, count) do
    receive do
      {^ref, _sql} -> drain(ref, count + 1)
    after
      0 -> count
    end
  end

  describe "the list" do
    test "opens on what nobody has taken, worst first, each linked to where it is decided", %{
      conn: conn,
      admin: admin
    } do
      approval = task!(admin, Approval.key(), name: "Approve the SYNTHETIC referral")
      outcome = task!(admin, Resolution.key(), name: "Settle the SYNTHETIC outcome")

      rows = rows(conn, admin, "/app/attention")

      assert Enum.map(rows, & &1["id"]) == ["resolution:#{outcome.id}", "approval:#{approval.id}"]
      assert [%{"_row_link_href" => "/app/recovery"}, %{"_row_link_href" => href}] = rows

      # The link opens, as the person.
      assert {:error, {:redirect, _to}} = live(sign_in(conn, admin), href)
    end

    test "each view can be chosen on the page, and the page of it turned", %{
      conn: conn,
      admin: admin
    } do
      approval = "approval:#{task!(admin, Approval.key()).id}"
      outcome = "resolution:#{task!(admin, Resolution.key()).id}"
      paused = "run:#{waiting_run!(admin, :budget, paused_at: DateTime.utc_now()).id}"

      {:ok, view, _html} = live(sign_in(conn, admin), "/app/attention")
      render_async(view, 5_000)
      assert_push_event(view, "a2ui:messages", %{messages: messages})

      state =
        Enum.find_value(messages, &get_in(&1, ["createSurface", "dataModel", "query"]))

      for {preset, expected} <- [
            {"shelved", [paused]},
            {"all", [outcome, approval, paused]},
            {"blocked", [outcome]},
            {"rectified", []},
            {"waiting", [outcome, approval]}
          ] do
        # What the page sends: the state it was given, sort and all, with one thing changed.
        assert {%{"preset" => ^preset}, rows} = query!(view, %{state | "preset" => preset})
        assert {preset, Enum.map(rows, & &1["id"])} == {preset, expected}
      end

      assert {%{"page" => 2}, []} = query!(view, %{state | "page" => 2})
    end

    test "says its first view and when, in the reader's words and on their clock", %{
      conn: conn,
      admin: admin
    } do
      task = task!(admin, Approval.key())

      for {locale, waiting} <- [{"en", "Waiting"}, {"fr", "En attente"}] do
        conn = put_req_header(conn, "accept-language", locale)
        {:ok, view, _html} = live(sign_in(conn, admin), "/app/attention")
        render_async(view, 5_000)
        assert_push_event(view, "a2ui:messages", %{messages: messages})

        assert %{"components" => components, "dataModel" => %{"records" => [row]}} =
                 Enum.find_value(messages, & &1["createSurface"])

        assert %{"label" => ^waiting} = option(components, "waiting")
        assert row["since"] == LocalTime.stamp(task.inserted_at, locale)
      end
    end

    test "every task links to a page that opens", %{conn: conn, admin: admin} do
      for key <- [
            Approval.key(),
            AshEnterprise.Execution.InfoRequest.key(),
            AshEnterprise.Execution.HumanInput.key(),
            "review"
          ],
          do: task!(admin, key)

      rows = rows(conn, admin, "/app/attention")
      assert length(rows) == 4

      for %{"_row_link_href" => href} <- rows do
        assert {:error, {:redirect, %{to: to}}} = live(sign_in(conn, admin), href)
        assert {:ok, _view, _html} = live(sign_in(conn, admin), to)
      end
    end

    test "a source that could not be read is a row in it", %{conn: conn, admin: admin} do
      break!("ash_compliance_findings")

      capture_log(fn ->
        for preset <- ~w(waiting all blocked rectified) do
          assert [%{"id" => "unread:finding"}] =
                   rows(conn, admin, "/app/attention?q[preset]=#{preset}")
        end
      end)
    end
  end

  # The option a picker of the surface gives `value`, wherever the picker is.
  defp option(%{"value" => value, "label" => _} = option, value), do: option
  defp option(%{} = node, value), do: node |> Map.values() |> option(value)
  defp option([_ | _] = nodes, value), do: Enum.find_value(nodes, &option(&1, value))
  defp option(_leaf, _value), do: nil

  defp query!(view, state) do
    render_hook(
      view,
      "a2ui:message",
      AshEnterprise.A2uiMessage.ash_action(
        "attention",
        "query",
        %{"component" => "table", "query" => state},
        source: "data_grid"
      )
    )

    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    {updated(messages, "/query"), updated(messages, "/records")}
  end

  defp updated(messages, path) do
    Enum.find_value(messages, fn
      %{"updateDataModel" => %{"path" => ^path, "value" => value}} -> value
      _other -> nil
    end)
  end

  defp rows(conn, who, path) do
    {:ok, view, _html} = live(sign_in(conn, who), path)
    render_async(view, 5_000)
    assert_push_event(view, "a2ui:messages", %{messages: messages})

    %{"records" => records} =
      Enum.find_value(messages, &get_in(&1, ["createSurface", "dataModel"]))

    records
  end
end
