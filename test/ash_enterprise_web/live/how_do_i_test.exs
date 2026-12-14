defmodule AshEnterpriseWeb.HowDoITest do
  @moduledoc """
  "How do I…" where the work is: the command palette's group for the surface the
  person is on (`AshEnterpriseWeb.Shell.here/2`, `AshA2ui.Shell`'s `here` entries)
  and the line under each launcher card (`AshEnterpriseWeb.LauncherLive`), both
  from `AshEnterprise.Journeys.JourneyGuide` read as the person
  (`AshEnterprise.Guides`).

  What must not happen comes first: a guide shown to someone who may not read it,
  a guide no approved run proves now, an empty group where there is nothing to
  offer, and English headings or titles for a French reader.

  Some tests point `config :ash_journeys` at another lock or other journeys, so the
  suite is not async.

  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.{Assistant, Guides}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Journeys.{Offboarding, Teams}
  alias AshEnterprise.Test.AuditJourney
  alias AshEnterpriseWeb.Shell
  alias AshJourneys.{Lock, Tour}

  @offboarding "Revoke a leaver's access"
  @team "Create a team and rename it"

  setup %{conn: conn} do
    admin = tenant!()
    # No grants: every signed-in person can open users and teams.
    reader = member!(admin, "Reader", [])
    %{conn: sign_in(conn, reader.user), admin: admin, reader: reader}
  end

  defp sign_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp configure!(key, value) do
    previous = Application.fetch_env(:ash_journeys, key)
    Application.put_env(:ash_journeys, key, value)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ash_journeys, key, value)
        :error -> Application.delete_env(:ash_journeys, key)
      end
    end)
  end

  defp palette(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_hook(element(view, "#a2ui-shell"), "shell:open", %{"mode" => "palette"})
    view
  end

  # The labels of the rows under the palette's here heading, in order.
  defp here(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#a2ui-shell-list > li")
    |> Enum.drop_while(&(LazyHTML.attribute(&1, "id") != ["a2ui-shell-here"]))
    |> Enum.drop(1)
    |> Enum.take_while(&(LazyHTML.attribute(&1, "role") == ["option"]))
    |> Enum.map(&(&1 |> LazyHTML.query("span:first-child") |> LazyHTML.text() |> String.trim()))
  end

  # Approved runs copied under `tmp_dir`, the English offboarding entry pointed at
  # another declaration than the current one.
  defp stale_offboarding!(tmp_dir) do
    source = Path.join(Application.app_dir(:ash_enterprise), "priv/journeys")
    target = Path.join(tmp_dir, "priv/journeys")
    File.mkdir_p!(Path.dirname(target))
    File.cp_r!(source, target)

    lock_file = Path.join(target, "journeys.lock.json")

    stale =
      lock_file
      |> File.read!()
      |> JSON.decode!()
      |> put_in(["journeys", "revoke_a_leavers_access", "en", "hash"], String.duplicate("0", 64))

    File.write!(lock_file, JSON.encode!(stale))
    configure!(:root, tmp_dir)
  end

  describe "the palette's How do I… group" do
    test "on users, it leads the palette and lists the offboarding guide, which it opens",
         %{conn: conn} do
      view = palette(conn, ~p"/app/users")

      assert has_element?(view, "#a2ui-shell-here", "How do I…")
      assert has_element?(view, "#a2ui-shell-item-1", @offboarding)
      # The team journey does not walk users. "Show me" follows its guide.
      assert here(view) == [@offboarding, "Show me: " <> @offboarding]

      assert {:error, {_kind, %{to: "/app/guide/revoke_a_leavers_access"}}} =
               view |> element("#a2ui-shell-item-1") |> render_click()
    end

    test "Show me plays the tour of the surface the person is on, and nothing else",
         %{conn: conn} do
      view = palette(conn, ~p"/app/users")

      assert has_element?(view, "#a2ui-shell-item-2", "Show me: " <> @offboarding)
      view |> element("#a2ui-shell-item-2") |> render_click()

      assert_push_event(view, "a2ui:tour", %{
        tour: %{locale: "en", steps: [_ | _]},
        options: %{}
      })
    end

    test "Show me plays nothing for a guide with no proven tour of the surface", %{reader: reader} do
      context = %{actor: reader.actor, surface: :users}
      socket = %Phoenix.LiveView.Socket{}

      # The team journey takes no step on users; the server reads the tour, not the line.
      assert {:ok, ^socket} =
               Shell.invoke(
                 {:action, "tour", %{"guide" => "create_and_rename_a_team"}},
                 context,
                 socket
               )

      assert {:ok, %{private: %{live_temp: %{push_events: [["a2ui:tour", _payload]]}}}} =
               Shell.invoke(
                 {:action, "tour", %{"guide" => "revoke_a_leavers_access"}},
                 context,
                 socket
               )
    end

    test "on a surface no journey walks, it is absent, not empty", %{conn: conn} do
      view = palette(conn, ~p"/app/business-units")

      assert has_element?(view, "#a2ui-shell-item-0")
      refute has_element?(view, "#a2ui-shell-here")
      refute render(view) =~ "How do I"
    end
  end

  describe "a guide's tour" do
    test "is the main persona's steps on the surface, each anchored, as the reader may read it",
         %{reader: reader} do
      guide = AshEnterprise.Surfaces.fetch!(:guide_revoke_a_leavers_access)

      for locale <- ["en", "fr"] do
        assert {:ok, %{locale: ^locale, steps: [_ | _] = steps, continues: _}} =
                 Guides.tour(guide.journey, "users", locale, reader.actor)

        # A step that only looks has no anchor; the one that acts points at its row's control.
        assert Enum.any?(
                 steps,
                 &match?(
                   %{anchor: %{selector: ~s([data-a2ui-action="deactivate"]), row: %{}}},
                   &1
                 )
               )
      end
    end

    test "is none on a surface the main persona takes no step on, or for no reader", %{
      reader: reader
    } do
      guide = AshEnterprise.Surfaces.fetch!(:guide_revoke_a_leavers_access)

      assert {:error, [_ | _]} = Guides.tour(guide.journey, "teams", "en", reader.actor)
      assert {:error, [_ | _]} = Guides.tour(guide.journey, "users", "en", nil)
    end

    test "is played only when its approved run checked it, and refused with the reason if not" do
      guide = AshEnterprise.Surfaces.fetch!(:guide_revoke_a_leavers_access)
      {module, id} = guide.journey
      {:ok, declared} = Lock.declared([module])
      journey = declared[Atom.to_string(id)]
      {:ok, lock} = Lock.read(File.cwd!())

      for locale <- ["en", "fr"] do
        opts = [manifest_opts: AshEnterpriseWeb.Locale.a2ui_opts(locale)]
        {:ok, tour} = Tour.for_surface(File.cwd!(), lock, journey, "users", locale, opts)
        {:ok, _entry, manifest} = Lock.verify(File.cwd!(), lock, "#{id}", journey, locale, opts)

        # Checked: the approved run played each of its steps and found its element.
        assert Guides.unchecked(tour, manifest) == []

        # Unchecked: a run that never played it, or one that did not find a step.
        for value <- [nil, false] do
          unchecked = %{
            manifest
            | steps: Enum.map(manifest.steps, &%{&1 | tour_checked: value})
          }

          reasons = Guides.unchecked(tour, unchecked)
          assert length(reasons) == length(tour.steps)

          for {reason, step} <- Enum.zip(reasons, tour.steps) do
            assert reason ==
                     "the approved run #{manifest.run_id} did not check the tour of surface " <>
                       "users at step #{step.name} (tour_checked is #{inspect(value)}), so it " <>
                       "is not shown"
          end
        end
      end
    end

    test "is none for a journey no approved run proves", %{reader: reader} do
      assert {:error, [_ | _] = reasons} =
               Guides.tour(
                 {AshEnterpriseWeb.E2E.SearchJourney, :search_the_teams},
                 "teams",
                 "en",
                 reader.actor
               )

      assert Enum.any?(reasons, &(&1 =~ "search_the_teams"))
    end
  end

  describe "the launcher's How do I… lines" do
    test "a card whose surface a proven journey walks links its guides", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/app")
      render_async(view, 5_000)

      assert has_element?(view, "#launch-users-how", "How do I…")

      assert has_element?(
               view,
               ~s(#launch-users-how-guide_revoke_a_leavers_access[href="/app/guide/revoke_a_leavers_access"]),
               @offboarding
             )

      assert has_element?(view, "#launch-teams-how-guide_create_and_rename_a_team", @team)
      refute has_element?(view, "#launch-users-how-guide_create_and_rename_a_team")
      refute has_element?(view, "#launch-business_units-how")
    end
  end

  test "in fr, the heading and the guide titles are French", %{conn: conn, reader: reader} do
    conn = put_req_header(conn, "accept-language", "fr")
    [%{title: title}] = Guides.for_surface(:users, "fr", reader.actor)
    assert title != @offboarding

    view = palette(conn, ~p"/app/users")
    assert has_element?(view, "#a2ui-shell-here", "Comment faire…")
    assert has_element?(view, "#a2ui-shell-item-1", title)
    refute has_element?(view, "#a2ui-shell-here", "How do I")

    {:ok, launcher, _html} = live(conn, ~p"/app")
    render_async(launcher, 5_000)
    assert has_element?(launcher, "#launch-users-how", "Comment faire…")
    assert has_element?(launcher, "#launch-users-how-guide_revoke_a_leavers_access", title)
    refute has_element?(launcher, "#launch-users-how", @offboarding)
  end

  @tag :tmp_dir
  test "a journey whose lock entry is made stale disappears from both places",
       %{conn: conn, tmp_dir: tmp_dir} do
    stale_offboarding!(tmp_dir)

    view = palette(conn, ~p"/app/users")
    refute has_element?(view, "#a2ui-shell-here")
    assert here(view) == []

    {:ok, launcher, _html} = live(conn, ~p"/app")
    render_async(launcher, 5_000)
    refute has_element?(launcher, "#launch-users-how")
    # Only the stale one goes: the team journey is still proven.
    assert has_element?(launcher, "#launch-teams-how-guide_create_and_rename_a_team")
  end

  describe "a person who cannot open a surface" do
    # The audit journey's main persona acts on the audit trail, whose door needs a
    # read grant on the event log. No approved run proves it, so it is offered to
    # nobody; what the person may read is the read the group and the lines are
    # built from.
    setup %{admin: admin} do
      configure!(:journeys, [Offboarding, Teams, AuditJourney])
      %{auditor: member!(admin, "Auditor", [{EventLog, :read, :global}])}
    end

    test "is offered none of its guides, in the palette or on the launcher",
         %{conn: conn, reader: reader, auditor: auditor} do
      for surface <- ["audit", "launcher"] do
        ids = fn actor ->
          {:ok, guides} = Assistant.journeys_for_surface(surface, "en", actor: actor)
          Enum.map(guides, & &1.id)
        end

        refute "read_an_audit_entry" in ids.(reader.actor)
        assert "read_an_audit_entry" in ids.(auditor.actor)
      end

      refute Map.has_key?(Shell.entries(%{actor: reader.actor, surface: :audit}), :here)
      assert Guides.by_surface("en", reader.actor) |> Map.get("audit") == nil

      {:ok, launcher, _html} = live(conn, ~p"/app")
      render_async(launcher, 5_000)
      refute has_element?(launcher, "#launch-audit")
      refute has_element?(launcher, "#launch-audit-how")
      refute render(launcher) =~ "Read an audit entry"
    end

    test "is not offered a guide without an actor" do
      assert Guides.for_surface(:users, "en", nil) == []
      assert Guides.by_surface("en", nil) == %{}
    end
  end
end
