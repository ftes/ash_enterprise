defmodule AshEnterpriseWeb.RecordLiveTest do
  @moduledoc """
  The record page, `/app/r/:surface/:id` (`AshEnterprise.RecordPage`). What must not happen
  comes first: a record of another organization, one the reader may not read, a deleted one
  and a malformed id, which all answer alike; a licence number the reader may not see, in a
  value, a title, a related list or a link; an action they may not take. Each is asked as
  somebody who may, too, so that a page that shows nothing to anyone does not pass.
  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  require Ash.Query

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Accounts.Team
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Clinic, Clinician, Credential}
  alias AshEnterprise.{Explore, Flags, RecordPage}
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.RecordPage.{Acts, Page}
  alias AshEnterprise.Security.UserRole
  alias AshEnterprise.Test.DailyFixtures

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @reads [{Credential, :read, :global}, {Clinician, :read, :global}, {Clinic, :read, :global}]
  @not_found "That record was not found, or it is not yours."

  setup do
    admin = DailyFixtures.tenant!()
    as = [actor: admin.actor, tenant: admin.tenant]
    clinic = Credentialing.register_clinic!("North Clinic", as)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthia", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        as
      )

    credential =
      Credentialing.record_credential!(
        %{
          kind: :licence,
          number: "SYN-SECRET",
          issuer: "Board of North",
          expires_on: ~D[2030-03-01],
          clinician_id: clinician.id
        },
        as
      )

    %{
      admin: admin,
      as: as,
      clinic: clinic,
      clinician: clinician,
      credential: credential,
      sees: DailyFixtures.member!(admin, "Sees", [{@number_key, :read, :global} | @reads]),
      reader: DailyFixtures.member!(admin, "Reader", @reads)
    }
  end

  defp turn_on!(admin, flags \\ ["ont_record_page"]) do
    for flag <- flags,
        do: Flags.set_flag!(flag, %{state: :on}, actor: admin.actor, tenant: admin.tenant)

    :ok
  end

  defp sign_in(person) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp at(resource, id) when is_atom(resource), do: "/app/r/#{inspect(resource)}/#{id}"
  defp at(key, id), do: "/app/r/#{key}/#{id}"

  # The page at `path` as `person`, and what each of its surfaces was first sent.
  defp opened(person, path) do
    {:ok, view, _html} = live(sign_in(person), path)
    count = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("[phx-hook=AshA2ui]")
    {view, Enum.reduce(count, %{}, fn _surface, sent -> Map.merge(sent, created(view)) end)}
  end

  defp created(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    for %{"createSurface" => %{"surfaceId" => id}} <- messages, into: %{}, do: {id, messages}
  end

  defp records(messages) do
    %{"dataModel" => model} = Enum.find_value(messages, & &1["createSurface"])
    model["records"]
  end

  defp text(sent), do: Jason.encode!(sent)

  defp turned_away(person, path) do
    assert {:error, {:live_redirect, %{to: "/app", flash: %{"error" => said}}}} =
             live(sign_in(person), path)

    said
  end

  defp tell(view, surface, name, context),
    do: render_hook(view, "a2ui:message", A2uiMessage.ash_action(surface, name, context))

  describe "with the flag off" do
    test "the address is the redirect it was, whoever asks and whatever for", ctx do
      %{credential: %{id: id}} = ctx

      for {address, to} <- [
            {at("credentials", id), "/app/credentialing?ctx[credential]=#{id}"},
            {at("record", "credentials:#{id}"), "/app/credentialing?ctx[credential]=#{id}"},
            {at("legacy_users", id), "/app/legacy-users"},
            {at("credentials", Ash.UUID.generate()), "/app"},
            {at(Clinician, ctx.clinician.id), "/app"}
          ] do
        conn = get(sign_in(ctx.admin), address)
        assert conn.status == 302
        assert URI.decode(redirected_to(conn)) == to
      end

      assert redirected_to(get(build_conn(), at("credentials", id))) == "/sign-in"
    end

    test "a page reached without the router's plug leaves by a full request", ctx do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}, current_user: ctx.admin.actor}
      }

      params = %{"surface" => "credentials", "id" => ctx.credential.id}
      assert {:ok, socket} = AshEnterpriseWeb.RecordLive.mount(params, %{}, socket)
      assert {:redirect, %{to: "/app/r/credentials/" <> _id}} = socket.redirected
    end

    test "no link and no type of Explore leads to it", ctx do
      assert RecordPage.key_for(Clinician, ctx.admin.actor) == nil
      assert RecordPage.key_for(Credential, ctx.admin.actor) == "credentials"
      refute RecordPage.names_type?(inspect(Clinician), ctx.admin.actor)
    end
  end

  describe "a record that is not the reader's" do
    setup ctx, do: turn_on!(ctx.admin)

    test "answers as one that is not there: another organization's, unreadable, deleted, no id",
         ctx do
      other = DailyFixtures.tenant!()

      theirs =
        Credentialing.register_clinic!("Other Clinic", actor: other.actor, tenant: other.tenant)

      team =
        Ash.create!(
          Team,
          %{name: "Gone Team", owning_business_unit_id: ctx.admin.user.owning_business_unit_id},
          ctx.as
        )

      {_view, sent} = opened(ctx.admin, at(Team, team.id))
      assert text(sent) =~ "Gone Team"
      Ash.destroy!(team, ctx.as)

      own_rows = DailyFixtures.member!(ctx.admin, "Own rows", [{Clinic, :read, :basic}])
      nothing = DailyFixtures.member!(ctx.admin, "Nothing", [])

      for {person, address} <- [
            {ctx.admin, at(Clinic, theirs.id)},
            {ctx.admin, at(Team, team.id)},
            {ctx.admin, at(Clinic, Ash.UUID.generate())},
            {ctx.admin, at(Clinic, "not-an-id")},
            {ctx.admin, at("credentials", "not-an-id")},
            {ctx.admin, at("AshEnterprise.No.Such", ctx.clinic.id)},
            {ctx.admin, at("record", "record:#{ctx.clinic.id}")},
            {ctx.admin, at("record", ctx.clinic.id)},
            {own_rows, at(Clinic, ctx.clinic.id)},
            {nothing, at(Clinic, ctx.clinic.id)}
          ] do
        assert turned_away(person, address) == @not_found, address
      end
    end

    test "a type Explore does not offer has no page, for an administrator either", ctx do
      for resource <- [AshEnterprise.Accounts.User, AshEnterprise.Accounts.ApiKey] do
        assert turned_away(ctx.admin, at(resource, ctx.admin.user.id)) == @not_found
      end
    end

    test "a selection in the address or a message opens no other record", ctx do
      other = Credentialing.register_clinic!("South Clinic", ctx.as)

      {view, sent} = opened(ctx.admin, at(Clinic, ctx.clinic.id) <> "?ctx[record]=#{other.id}")
      assert text(sent) =~ "North Clinic"
      refute text(sent) =~ "South Clinic"

      tell(view, "record", "context_select", %{"context" => "record", "value" => other.id})
      assert_redirect(view, "/app")
    end
  end

  describe "a column the reader may not see" do
    setup ctx, do: turn_on!(ctx.admin)

    test "is nowhere on the record's page, nor in a list on another's", ctx do
      for {person, seen?} <- [{ctx.sees, true}, {ctx.reader, false}],
          address <- [at("credentials", ctx.credential.id), at(Clinician, ctx.clinician.id)] do
        {view, sent} = opened(person, address)
        # Their own page has no field policy in common with the test: the rest is there.
        assert text(sent) =~ "Board of North"
        assert text(sent) =~ "SYN-SECRET" == seen?, "#{address}: #{inspect(person.email)}"
        refute page_title(view) =~ "SYN-SECRET"
      end
    end

    test "a related record they may not read is neither linked nor named", ctx do
      only = DailyFixtures.member!(ctx.admin, "Only", [{Credential, :read, :global}])

      own =
        DailyFixtures.member!(ctx.admin, "Own", [
          {Credential, :read, :global},
          {Clinician, :read, :basic}
        ])

      {_view, sent} = opened(ctx.reader, at("credentials", ctx.credential.id))
      assert text(sent) =~ "Synthia"
      assert text(sent) =~ at(Clinician, ctx.clinician.id)

      for person <- [only, own] do
        {_view, sent} = opened(person, at("credentials", ctx.credential.id))
        refute text(sent) =~ "Synthia"
        refute text(sent) =~ ctx.clinician.id
      end
    end
  end

  describe "the actions" do
    setup ctx, do: turn_on!(ctx.admin)

    test "are those the person may take, and the others are absent", ctx do
      acts = fn person ->
        {:ok, opened} = RecordPage.open("credentials", ctx.credential.id, person.actor)
        Acts.for_reader(opened, person.actor).names
      end

      assert acts.(ctx.admin) == ["request_activation", "open_case"]
      assert acts.(ctx.reader) == []

      {_view, sent} = opened(ctx.reader, at("credentials", ctx.credential.id))
      refute text(sent) =~ "Ask to activate"
      {_view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id))
      assert text(sent) =~ "Ask to activate"
    end

    test "one that is not offered is refused when a message names it", ctx do
      {view, _sent} = opened(ctx.reader, at("credentials", ctx.credential.id))
      tell(view, "record", "request_activation", %{"record_id" => ctx.credential.id})
      assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
      refute text(messages) =~ "Asked"
      assert Ash.reload!(ctx.credential, ctx.as).status == :pending
      assert [] = Ash.read!(AshEnterprise.Execution.Invocation, ctx.as)
    end

    test "a type with one that cannot be drawn whole offers none, and leads to its own page",
         ctx do
      # `approvals` asks before it refuses, and draws it in red: a composed page has neither.
      for %{resource: resource} = type <- Explore.types(ctx.admin.actor) do
        opened = %{
          key: type.key,
          id: Ash.UUID.generate(),
          resource: resource,
          record: struct(resource, id: Ash.UUID.generate()),
          name: nil,
          own_page: nil
        }

        acts = Acts.for_reader(opened, ctx.admin.actor)
        # Every type's page can be composed, and so can every list on one.
        assert %{} = Page.record!(opened, ctx.admin.actor)
        lists = Enum.map(Page.relationships(resource).many, & &1.name)
        assert Page.related!(opened, ctx.admin.actor, lists) |> is_list()
        assert length(acts.names) == length(acts.actions)
      end
    end
  end

  describe "the page" do
    setup ctx, do: turn_on!(ctx.admin)

    test "has the record, its links, its lists and the way to its own page", ctx do
      {view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id))
      record = sent["record"]

      assert [%{"id" => id}] = records(record)
      assert id == ctx.credential.id
      assert text(record) =~ "/app/credentialing?ctx"
      assert page_title(view) =~ "Credential"

      {view, sent} = opened(ctx.admin, at(Clinician, ctx.clinician.id))
      assert page_title(view) =~ "Synthia"
      assert Map.keys(sent) == ["record", "record_credentials"]
      assert text(sent["record_credentials"]) =~ at("credentials", ctx.credential.id)
      assert text(sent["record"]) =~ at(Clinic, ctx.clinic.id)
    end

    test "a list with nothing in it takes no room", ctx do
      alone = Credentialing.register_clinic!("Empty Clinic", ctx.as)
      {_view, sent} = opened(ctx.admin, at(Clinic, alone.id))
      assert Map.keys(sent) == ["record"]
      {_view, sent} = opened(ctx.admin, at(Clinic, ctx.clinic.id))
      assert Map.keys(sent) == ["record", "record_clinicians"]
    end

    test "a façade record is drawn as any other", _ctx do
      seeded = Seeder.seed_legacy_estate()
      admin = %{user: seeded.user, actor: DailyFixtures.actor(seeded.user)}
      turn_on!(Map.put(admin, :tenant, seeded.organization.id))

      legacy =
        AshEnterprise.Legacy.User
        |> Ash.Query.limit(1)
        |> Ash.read_one!(actor: admin.actor, tenant: seeded.organization.id)

      {_view, sent} = opened(admin, at(AshEnterprise.Legacy.User, legacy.id))
      assert text(sent) =~ to_string(legacy.email)
    end

    test "a person's name and address have their receipts for a steward, and only then", ctx do
      person = DailyFixtures.person!(ctx.admin, "ada@example.test", "Ada Park")
      {_view, sent} = opened(ctx.admin, at("people", person.id))
      assert text(sent) =~ "ada@example.test"
      refute text(sent) =~ "#{person.id}#name"
      refute text(sent) =~ "#{person.id}#email"

      turn_on!(ctx.admin, ["ont_why", "ont_steward_why"])
      {_view, sent} = opened(ctx.admin, at("people", person.id))
      assert text(sent) =~ "Ada Park"
      assert [%{"_receipt_name" => [%{"address" => address}]}] = records(sent["record"])
      assert address =~ "#{person.id}#name"
      assert text(sent) =~ "#{person.id}#email"
    end

    test "a grant taken away while it is open closes it at the next message", ctx do
      {view, _sent} = opened(ctx.reader, at(Clinic, ctx.clinic.id))

      UserRole
      |> Ash.Query.filter(user_id == ^ctx.reader.user.id)
      |> Ash.read!(authorize?: false)
      |> Enum.each(&Ash.destroy!(&1, authorize?: false))

      tell(view, "record", "refresh", %{})
      assert_redirect(view, "/app")
    end

    test "and the flag turned off closes it too", ctx do
      {view, _sent} = opened(ctx.admin, at(Clinic, ctx.clinic.id))
      Flags.turn_off_flag!(Flags.get_flag!("ont_record_page", ctx.as), ctx.as)
      tell(view, "record", "refresh", %{})
      assert_redirect(view, "/app")
    end
  end
end
