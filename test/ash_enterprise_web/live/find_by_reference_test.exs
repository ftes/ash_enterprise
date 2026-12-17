defmodule AshEnterpriseWeb.FindByReferenceTest do
  @moduledoc """
  ctrl+k finds a record by its reference (`AshEnterpriseWeb.Shell`), as the person
  typing: what they may not read is neither listed nor mentioned, a column they may not see
  is not looked in, and a lookup costs at most one read for each surface that declares a
  reference the text can be. SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  # The clinic's demo data ingests its licence documents into the evidence store.
  @moduletag evidence: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import Phoenix.LiveViewTest

  require Ash.Query

  alias AshEnterprise.Credentialing.DemoData
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Security.UserRole
  alias AshEnterprise.Surfaces.Search
  alias AshEnterpriseWeb.A2ui.CredentialUI

  @shell "#a2ui-shell"
  @header "#a2ui-shell-records"

  setup do
    admin = tenant!()
    clinic = DemoData.populate(admin.tenant)

    %{
      admin: admin,
      tenant: admin.tenant,
      coordinator: clinic.coordinator,
      credential: clinic.case_credential
    }
  end

  defp actor(user, tenant),
    do: ActorContext.attach(user, ActorContext.build(user, tenant: tenant))

  # The person keeps the rows and loses the licence-number column.
  defp hide_numbers!(user, tenant) do
    UserRole
    |> Ash.Query.filter(user_id == ^user.id and role.name == "Credential numbers")
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> Enum.each(&Ash.destroy!(&1, authorize?: false, tenant: tenant))
  end

  defp name_of(credential, ctx) do
    credential
    |> Ash.load!(:title, actor: actor(ctx.coordinator, ctx.tenant), tenant: ctx.tenant)
    |> Map.fetch!(:title)
  end

  # What the card of the chosen licence calls it, to the coordinator.
  defp said_name(ctx) do
    opts = [
      actor: actor(ctx.coordinator, ctx.tenant),
      tenant: ctx.tenant,
      catalog: :admin_v1
    ]

    state =
      AshA2ui.Info.context_state_for(CredentialUI, %{"credential" => ctx.credential.id}, opts)

    messages = AshA2ui.Info.build_surface(CredentialUI, opts ++ [context_state: state])

    Enum.find_value(
      messages,
      &get_in(&1, ["createSurface", "dataModel", "detail", "credential", "_record_name"])
    )
  end

  # `count` licences of one number.
  defp copies!(ctx, count) do
    for _copy <- 1..count do
      Ash.Seed.seed!(
        AshEnterprise.Credentialing.Credential,
        %{
          kind: :licence,
          number: "SYN-SAME",
          clinician_id: ctx.credential.clinician_id,
          organization_id: ctx.tenant,
          owner_id: ctx.admin.user.id,
          owning_business_unit_id: ctx.admin.user.owning_business_unit_id
        },
        tenant: ctx.tenant
      )
    end
  end

  defp open_launcher!(user, opts \\ []) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.put_session("user_token", token)
      |> Plug.Conn.put_req_header("accept-language", opts[:locale] || "en")

    {:ok, view, _html} = live(conn, ~p"/app/credentialing")
    render_hook(element(view, @shell), "shell:open", %{"mode" => opts[:mode] || "launcher"})
    view
  end

  defp type(view, text),
    do: view |> element("#a2ui-shell-form") |> render_change(%{"query" => text})

  # The pause and the read are two tasks, one after the other.
  defp answered(view) do
    render_async(view, 5_000)
    render_async(view, 5_000)
    view
  end

  defp find(view, text) do
    type(view, text)
    answered(view)
  end

  defp queries(fun) do
    me = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:ash_enterprise, :repo, :query],
      fn _event, _measurements, _metadata, _config -> send(me, id) end,
      nil
    )

    result = fun.()
    :telemetry.detach(id)
    {result, count(id, 0)}
  end

  defp count(id, n) do
    receive do
      ^id -> count(id, n + 1)
    after
      0 -> n
    end
  end

  describe "ctrl+k" do
    test "lists the record a licence number names, and opens it", ctx do
      view = ctx.coordinator |> open_launcher!() |> find(ctx.credential.number)

      assert has_element?(view, @header, "Records")
      assert has_element?(view, "#a2ui-shell-item-0", "matched on Number")
      # Called as its own page and its links call it, not by the text typed.
      assert has_element?(view, "#a2ui-shell-item-0", name_of(ctx.credential, ctx))

      view |> element("#a2ui-shell-item-0") |> render_click()
      assert_redirect(view, "/app/r/credentials/#{ctx.credential.id}")
    end

    test "Enter before the answer opens the one record it names", ctx do
      view = open_launcher!(ctx.coordinator)
      type(view, ctx.credential.number)

      view
      |> element("#a2ui-shell-form")
      |> render_submit(%{"query" => ctx.credential.number})

      {path, _flash} = assert_redirect(view, 5_000)
      assert path == "/app/r/credentials/#{ctx.credential.id}"
    end

    test "surfaces still narrow at once, and short text is not looked up", ctx do
      view = open_launcher!(ctx.coordinator)
      assert type(view, "cal") =~ "Calendar"

      view = find(view, "ca")
      refute has_element?(view, @header)
      assert has_element?(view, "#a2ui-shell-item-0")
    end

    test "the records go with the text that named them", ctx do
      view = ctx.coordinator |> open_launcher!() |> find(ctx.credential.number)
      assert has_element?(view, @header)

      # A space after it names the same record.
      type(view, ctx.credential.number <> " ")
      assert has_element?(view, @header)

      type(view, ctx.credential.number <> "9")
      refute has_element?(view, @header)
      refute view |> answered() |> has_element?(@header)
    end

    test "the palette looks nothing up", ctx do
      view = ctx.coordinator |> open_launcher!(mode: "palette") |> find(ctx.credential.number)
      refute has_element?(view, @header)
    end

    test "lists five records of a surface at most, and says that there are more", ctx do
      copies!(ctx, 7)
      view = ctx.coordinator |> open_launcher!() |> find("SYN-SAME")

      for n <- 0..4, do: assert(has_element?(view, "#a2ui-shell-item-#{n}", "Credentials"))
      refute has_element?(view, "#a2ui-shell-item-5")
      assert has_element?(view, "#a2ui-shell-status", "There are more records.")
    end

    test "reads in French", ctx do
      view = ctx.coordinator |> open_launcher!(locale: "fr") |> find(ctx.credential.number)
      assert has_element?(view, @header, "Enregistrements")
      assert has_element?(view, "#a2ui-shell-item-0", "correspondance sur Numéro")

      assert has_element?(view, @shell, "Ouvrir une surface")
      find(view, "NO-SUCH-LICENCE")
      assert has_element?(view, "#a2ui-shell-empty", "Aucune surface ne correspond.")
    end
  end

  describe "as the person typing" do
    test "a record of another organization is as absent as one that does not exist", ctx do
      other = tenant!()
      view = open_launcher!(other.user)

      for text <- [ctx.credential.number, "NO-SUCH-LICENCE"] do
        find(view, text)
        refute has_element?(view, @header)
        assert has_element?(view, "#a2ui-shell-empty")
        assert has_element?(view, "#a2ui-shell-status", "No record found.")
        refute has_element?(view, "#a2ui-shell-failed")
      end

      assert Search.find(ctx.credential.number, other.actor) == %{hits: [], failed: []}
    end

    test "a column they may not see is not looked in", ctx do
      hide_numbers!(ctx.coordinator, ctx.tenant)
      reader = actor(ctx.coordinator, ctx.tenant)

      # The row is theirs to read, by another of its references.
      assert Ash.get!(AshEnterprise.Credentialing.Credential, ctx.credential.id,
               actor: reader,
               tenant: ctx.tenant
             )

      refute Enum.any?(Search.entries(reader), &(:number in &1.fields))
      assert Enum.any?(Search.entries(reader), &(:registry_reference in &1.fields))
      assert Search.find(ctx.credential.number, reader) == %{hits: [], failed: []}

      view = ctx.coordinator |> open_launcher!() |> find(ctx.credential.number)
      refute has_element?(view, @header)
      assert has_element?(view, "#a2ui-shell-empty")
    end

    test "a chosen licence is said by its number only to whoever may see it", ctx do
      assert said_name(ctx) == ctx.credential.number

      hide_numbers!(ctx.coordinator, ctx.tenant)
      assert said_name(ctx) == ""
    end

    test "a person is found by their email by whoever may read them", ctx do
      email = to_string(ctx.coordinator.email)
      assert %{hits: hits, failed: []} = Search.find(email, ctx.admin.actor)
      assert Enum.any?(hits, &(&1.surface.key == :users and &1.id == ctx.coordinator.id))

      assert %{hits: [], failed: []} = Search.find(email, tenant!().actor)
    end
  end

  test "a hit's name leaves out what the reader may not read", ctx do
    blind =
      AshEnterprise.Test.DailyFixtures.member!(ctx.admin, "Credentials only", [
        {AshEnterprise.Credentialing.Credential, :read, :global},
        {AshPlatform.Security.Checks.RoleGrant.field_key(
           AshEnterprise.Credentialing.Credential,
           :number
         ), :read, :global}
      ])

    clinician =
      Ash.load!(ctx.credential, :clinician, authorize?: false, tenant: ctx.tenant).clinician

    %{hits: hits} = Search.find(ctx.credential.number, blind.actor)
    assert [%{label: label}] = Enum.filter(hits, &(&1.id == ctx.credential.id))
    assert label =~ "Licence"
    refute label =~ clinician.last_name

    # In the palette as well: the type's word, and no part of the clinician's name.
    view = blind.user |> open_launcher!() |> find(ctx.credential.number)
    assert has_element?(view, "#a2ui-shell-item-0", "Licence")
    item = view |> element("#a2ui-shell-item-0") |> render()
    refute item =~ clinician.last_name
    refute item =~ clinician.first_name
  end

  test "a lookup is one read for each surface the text can name a record of, at most", ctx do
    actor = ctx.admin.actor
    entries = Search.entries(actor)

    # A licence number is no id; a run id is text as well.
    by_text = Enum.count(entries, fn entry -> entry.fields -- [:id] != [] end)

    # A credential found is named as its page names it: its clinician is read, and the key
    # that opens the clinician's name.
    {_found, reads} = queries(fn -> Search.find(ctx.credential.number, actor) end)
    assert reads in 1..(by_text + 2)

    {_found, reads} = queries(fn -> Search.find(Ash.UUID.generate(), actor) end)
    assert reads in 1..length(entries)

    # Saying what may be searched asks nothing of the database.
    assert {_entries, 0} = queries(fn -> Search.entries(actor) end)
  end

  test "each surface gives at most as many records as asked for", ctx do
    actor = ctx.admin.actor

    copies!(ctx, 3)

    assert %{hits: [_, _], failed: []} = Search.find("SYN-SAME", actor, limit: 2)
  end
end
