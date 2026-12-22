defmodule AshEnterpriseWeb.ExploreLiveTest do
  @moduledoc """
  `/app/explore` in the browser's terms: who it opens for, what an address may ask, and what
  happens to an open page when the reader loses a grant. What must not happen comes first.
  `AshEnterprise.ExploreTest` asks the same of the page it composes. SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  require Ash.Query

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Clinic, Credential}
  alias AshEnterprise.Flags
  alias AshEnterprise.Security.UserRole
  alias AshEnterprise.Test.DailyFixtures

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @credentials "/app/explore?type=AshEnterprise.Credentialing.Credential"

  setup do
    admin = DailyFixtures.tenant!()
    opts = [actor: admin.actor, tenant: admin.tenant]
    clinic = Credentialing.register_clinic!("Clinic #{System.unique_integer([:positive])}", opts)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        opts
      )

    for {number, issuer} <- [{"SYN-A", "Board of North"}, {"SYN-B", "Board of South"}] do
      Credentialing.record_credential!(
        %{
          kind: :licence,
          number: number,
          issuer: issuer,
          expires_on: ~D[2030-03-01],
          clinician_id: clinician.id
        },
        opts
      )
    end

    reads = [{Credential, :read, :global}]

    %{
      admin: admin,
      sees: DailyFixtures.member!(admin, "Sees", [{@number_key, :read, :global} | reads]),
      reader: DailyFixtures.member!(admin, "Reader", reads)
    }
  end

  defp turn_on!(admin, flag \\ "ont_explore"),
    do: Flags.set_flag!(flag, %{state: :on}, actor: admin.actor, tenant: admin.tenant)

  defp sign_in(person) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # The page at `path` as `person`, and everything its first message says.
  defp opened(person, path) do
    {:ok, view, _html} = live(sign_in(person), path)
    {view, sent(view)}
  end

  # What the page's own surface was sent: the form that saves an exploration is another.
  defp sent(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    if Enum.any?(messages, &of_the_form?/1), do: sent(view), else: messages
  end

  defp of_the_form?(message),
    do: Enum.any?(Map.values(message), &(is_map(&1) and &1["surfaceId"] == "explore_save"))

  defp rows(messages) do
    Enum.find_value(messages, fn
      # The front has two lists, each under its own name.
      %{"createSurface" => %{"dataModel" => %{"records" => %{"table" => types}}}} -> types
      %{"createSurface" => %{"dataModel" => model}} -> model["records"]
      %{"updateDataModel" => %{"path" => "/records", "value" => rows}} -> rows
      _other -> nil
    end)
  end

  defp tell(view, name, context),
    do: render_hook(view, "a2ui:message", A2uiMessage.ash_action("explore", name, context))

  defp search(view, text) do
    tell(view, "query", %{"component" => "table", "query" => %{"search" => text}})
    sent(view)
  end

  describe "the flag" do
    test "off, the page is closed and the launcher does not offer it", ctx do
      assert {:error, {:redirect, %{to: "/app"}}} = live(sign_in(ctx.admin), "/app/explore")
      assert {:error, {:redirect, %{to: "/app"}}} = live(sign_in(ctx.admin), @credentials)

      {:ok, _view, html} = live(sign_in(ctx.admin), "/app")
      refute html =~ "/app/explore"
    end

    test "on, it opens for a member and gives them nothing else", ctx do
      turn_on!(ctx.admin)
      {_view, messages} = opened(ctx.reader, "/app/explore")
      names = Enum.map(rows(messages), & &1["name"])

      assert "Credential" in names
      refute "Clinic" in names
    end
  end

  describe "an address" do
    setup ctx, do: turn_on!(ctx.admin) && :ok

    test "of a type the reader may not read answers as one that is no type", ctx do
      for type <- [inspect(Clinic), "AshEnterprise.No.Such", "", "Elixir.System"] do
        assert {:error, {:live_redirect, %{to: "/app/explore", flash: flash}}} =
                 live(sign_in(ctx.reader), "/app/explore?" <> URI.encode_query(type: type))

        assert flash == %{"error" => "There is nothing to explore at that address."}
      end

      {_view, messages} = opened(ctx.admin, "/app/explore?type=#{inspect(Clinic)}")
      assert [_clinic] = rows(messages)
    end

    # Saved by someone who sees the numbers, opened by someone who does not.
    test "saved by one who sees a column asks nothing of it for one who does not", ctx do
      address = @credentials <> "&" <> Plug.Conn.Query.encode(q: [search: "SYN-A"])

      {_view, seen} = opened(ctx.sees, address)
      assert [%{"issuer" => "Board of North"}] = rows(seen)

      {_view, hidden} = opened(ctx.reader, address)
      assert rows(hidden) == []

      for q <- [
            [sort: [field: "number", dir: "asc"]],
            [filters: [number: "SYN-A"]],
            [ranges: [number: [from: "SYN-A", to: ""]]],
            [preset: "expiring"]
          ] do
        {_view, messages} =
          opened(ctx.reader, @credentials <> "&" <> Plug.Conn.Query.encode(q: q))

        # Dropped, not answered: the page as it opens with no question.
        assert length(rows(messages)) == 2, inspect(q)
        refute JSON.encode!(rows(messages)) =~ "SYN-", inspect(q)
      end
    end

    test "takes what the reader chose and nothing the page showed", ctx do
      {view, _messages} = opened(ctx.sees, @credentials)
      assert [%{"issuer" => "Board of North"}] = rows(search(view, "north"))
      path = assert_patch(view)

      assert URI.decode_query(URI.parse(path).query) == %{
               "type" => inspect(Credential),
               "q[search]" => "north",
               "q[page]" => "1",
               "q[sort][field]" => "created_on",
               "q[sort][dir]" => "desc"
             }
    end

    test "of an instant says the type keeps no earlier versions, and changes nothing", ctx do
      {view, _messages} = opened(ctx.reader, @credentials <> "&as_of=2026-01-01T00:00:00Z")
      assert has_element?(view, "#explore-as-of", "keep no earlier versions")

      assert has_element?(
               view,
               ~s|#explore-as-of a[href="#{@credentials}"]|
             )

      {view, _messages} =
        opened(
          ctx.admin,
          "/app/explore?type=AshEnterprise.Canonical.CalendarEvent&as_of=2026-01-01T00:00:00Z"
        )

      assert has_element?(view, "#explore-as-of", "as they were at")
    end

    test "of a scenario shows none of the live records of a type that has no rows in one", ctx do
      for world <- ["plan:winter", "nonsense", ""] do
        assert {:error, {:live_redirect, %{to: "/app/explore", flash: %{"error" => said}}}} =
                 live(sign_in(ctx.admin), @credentials <> "&world=" <> world)

        assert said =~ "only shows the live records"
      end

      # A planning run is of a scenario: this one names none that is there.
      address = "/app/explore?type=AshEnterprise.Planning.Run&world=plan:winter"
      {_view, messages} = opened(ctx.admin, address)
      assert rows(messages) in [nil, []]
    end
  end

  describe "an open page" do
    setup ctx, do: turn_on!(ctx.admin) && :ok

    test "forgets a type whose grant was taken away, at the next click", ctx do
      {view, _messages} = opened(ctx.reader, @credentials)
      assert [_one] = rows(search(view, "north"))
      take_roles!(ctx.reader)

      tell(view, "query", %{"component" => "table", "query" => %{"search" => "south"}})
      assert_redirect(view, "/app/explore")
    end

    test "forgets a column whose grant was taken away, at the next click", ctx do
      {view, _messages} = opened(ctx.sees, @credentials)
      assert [_one] = rows(search(view, "syn-a"))

      take_roles!(ctx.sees)
      give_role!(ctx.admin, ctx.sees, [{Credential, :read, :global}])
      assert rows(search(view, "syn-a")) == []
      assert [_one] = rows(search(view, "north"))
    end
  end

  describe "in French" do
    setup ctx, do: turn_on!(ctx.admin) && :ok

    test "the types, the columns and the page's own words are French", ctx do
      conn = ctx.reader |> sign_in() |> Plug.Conn.put_req_header("accept-language", "fr")
      {:ok, view, _html} = live(conn, "/app/explore")
      text = JSON.encode!(sent(view))
      assert text =~ "Explorer"
      assert "Justificatif" in Enum.map(rows(JSON.decode!(text)), & &1["name"])

      {:ok, view, _html} = live(conn, @credentials <> "&as_of=2026-01-01T00:00:00Z")
      text = JSON.encode!(sent(view))
      assert text =~ "Tous les types"
      refute text =~ ~s("Issuer")
      assert has_element?(view, "#explore-as-of", "Revenir à maintenant")
    end
  end

  # What they hold in the tenant, taken away as an administrator would.
  defp take_roles!(person) do
    UserRole
    |> Ash.Query.filter(user_id == ^person.user.id)
    |> Ash.read!(authorize?: false, tenant: person.tenant)
    |> Enum.each(&Ash.destroy!(&1, authorize?: false, tenant: person.tenant))
  end

  defp give_role!(admin, person, grants) do
    other = DailyFixtures.member!(admin, "Again", grants)

    [held] =
      UserRole
      |> Ash.Query.filter(user_id == ^other.user.id)
      |> Ash.read!(authorize?: false, tenant: admin.tenant)

    UserRole
    |> Ash.Changeset.for_create(
      :assign,
      %{
        user_id: person.user.id,
        role_id: held.role_id,
        scoping_business_unit_id: admin.user.owning_business_unit_id
      },
      authorize?: false,
      tenant: admin.tenant
    )
    |> Ash.create!()
  end
end
