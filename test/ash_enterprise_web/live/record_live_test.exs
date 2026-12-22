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

  use AshEnterpriseWeb.LiveSettled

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
  defp opened(person, path, locale \\ "en") do
    {:ok, view, _html} =
      live(sign_in(person) |> Plug.Conn.put_req_header("accept-language", locale), path)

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

  defp detail(messages) do
    %{"dataModel" => model} = Enum.find_value(messages, & &1["createSurface"])
    model["detail"]["record"]
  end

  # The page's own component: its heading, read from the record.
  defp root(messages), do: find_root(messages)

  defp find_root(%{"id" => "root"} = component), do: component
  defp find_root(%{} = map), do: map |> Map.values() |> find_root()
  defp find_root(list) when is_list(list), do: Enum.find_value(list, &find_root/1)
  defp find_root(_value), do: nil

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

      # The redirect comes from the action's task: the raw hook, then the redirect.
      Phoenix.LiveViewTest.render_hook(
        view,
        "a2ui:message",
        A2uiMessage.ash_action("record", "context_select", %{
          "context" => "record",
          "value" => other.id
        })
      )

      assert_redirect(view, "/app", 5_000)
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

    test "the record's name is the heading, and its type the small word over it", ctx do
      {_view, sent} = opened(ctx.admin, at(Clinic, ctx.clinic.id))
      assert %{"eyebrow" => "Clinic", "header" => header} = root(sent["record"])
      assert %{"title" => "name", "context" => "record", "path" => "/detail/record"} = header
      assert %{"name" => "North Clinic"} = detail(sent["record"])
    end

    test "an action that cannot be a header button is on the record's row, with its page's word",
         ctx do
      # `request_activation` is a generic action, and `open_case` shows by a rule: a header
      # button runs an update and shows by its own field.
      {_view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id))
      assert %{"header" => %{"actions" => []}} = root(sent["record"])
      assert text(sent["record"]) =~ "Ask to activate"
      assert text(sent["record"]) =~ "Open in Credentials"
    end

    test "one that is not offered is refused when a message names it", ctx do
      {view, _sent} = opened(ctx.reader, at("credentials", ctx.credential.id))
      tell(view, "record", "request_activation", %{"record_id" => ctx.credential.id})
      assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
      refute text(messages) =~ "Asked"
      assert Ash.reload!(ctx.credential, ctx.as).status == :pending
      assert [] = Ash.read!(AshEnterprise.Execution.Invocation, ctx.as)
    end

    test "every type's page can be composed, and its actions drawn as their pages say", ctx do
      # Everybody's page of every type can be composed, and so can every list on one.
      nobody = DailyFixtures.member!(ctx.admin, "Nothing", [])

      for {person, at_least} <- [{ctx.admin, 100}, {ctx.sees, 3}, {nobody, 0}] do
        types = Explore.types(person.actor)
        assert length(types) >= at_least

        for %{resource: resource} = type <- types do
          opened = %{
            key: type.key,
            id: Ash.UUID.generate(),
            resource: resource,
            record: struct(resource, id: Ash.UUID.generate()),
            name: nil,
            own_page: nil
          }

          acts = Acts.for_reader(opened, person.actor)
          assert %{} = Page.record!(opened, person.actor)
          lists = Enum.map(Page.relationships(resource).many, & &1.name)
          assert Page.related!(opened, person.actor, lists) |> is_list()
          assert acts.names == [] or acts.from != []
        end
      end
    end
  end

  describe "a person's page" do
    setup ctx do
      turn_on!(ctx.admin)
      ada = DailyFixtures.person!(ctx.admin, "ada@example.test", "Ada Park")
      event = DailyFixtures.event!(ctx.admin, "Quarterly review", 60, 30)
      DailyFixtures.attendee!(ctx.admin, event, ada)

      thread =
        DailyFixtures.thread!(ctx.admin, "slack", "Rota for May", [ada], [
          {:inbound, ada, "Can we move Friday?", 5}
        ])

      Map.merge(ctx, %{ada: ada, event: event, thread: thread})
    end

    test "lists the events and the conversations they are in, and nothing that is empty", ctx do
      {_view, sent} = opened(ctx.admin, at("people", ctx.ada.id))

      assert Map.keys(sent) == [
               "record",
               "record_attendances",
               "record_attended_events",
               "record_conversations",
               "record_history",
               "record_sent_messages"
             ]

      assert [%{"id" => id}] = records(sent["record_attended_events"])
      assert id == ctx.event.id
      assert text(sent["record_attended_events"]) =~ "Quarterly review"
      # An answer to an invitation says to which.
      assert text(sent["record_attendances"]) =~ "Quarterly review"
      assert text(sent["record_sent_messages"]) =~ "Can we move Friday?"
      assert [%{"id" => id}] = records(sent["record_conversations"])
      assert id == ctx.thread.id
      assert text(sent["record_conversations"]) =~ "Rota for May"
    end

    test "a list through a join has only what the reader may read of both sides", ctx do
      owner = DailyFixtures.member!(ctx.admin, "Other owner", [])

      theirs =
        DailyFixtures.thread!(owner, "slack", "Not for the admin", [ctx.ada], [
          {:inbound, ctx.ada, "Between us", 5}
        ])

      {_view, sent} = opened(ctx.admin, at("people", ctx.ada.id))
      refute text(sent) =~ theirs.id
      refute text(sent) =~ "Not for the admin"

      # An event they may read, with an invitation they may not: that Ada is asked is not said.
      whist = DailyFixtures.event!(ctx.admin, "Whist drive", 90, 30)
      DailyFixtures.attendee!(owner, whist, ctx.ada)
      {_view, sent} = opened(ctx.admin, at("people", ctx.ada.id))
      assert text(sent) =~ "Quarterly review"
      refute text(sent) =~ "Whist drive"

      # And an invitation they may read, to an event they may not.
      secret = DailyFixtures.event!(owner, "Board dinner", 90, 30)
      DailyFixtures.attendee!(ctx.admin, secret, ctx.ada)
      {_view, sent} = opened(ctx.admin, at("people", ctx.ada.id))
      refute text(sent) =~ "Board dinner"

      # One who reads the person and no conversation sees no list of them, and no heading.
      person =
        DailyFixtures.member!(ctx.admin, "People", [
          {"AshEnterprise.Canonical.Person", :read, :basic}
        ])

      mine = DailyFixtures.person!(person, "mine@example.test", "Mine Own")
      DailyFixtures.thread!(ctx.admin, "slack", "Rota for June", [mine], [])
      {_view, sent} = opened(person, at(AshEnterprise.Canonical.Person, mine.id))
      assert Map.keys(sent) == ["record"]
      refute text(sent) =~ "onversation"
    end
  end

  describe "the history" do
    setup ctx do
      turn_on!(ctx.admin)
      log = {AshEnterprise.Audit.EventLog, :read, :global}

      credential =
        Credentialing.correct_credential!(
          ctx.credential,
          %{number: "SYN-SECOND", issuer: "Board of South"},
          ctx.as
        )

      %{
        credential: credential,
        # Both hold the log's grant; only one may see the number.
        sees:
          DailyFixtures.member!(ctx.admin, "Sees and audits", [
            log,
            {@number_key, :read, :global} | @reads
          ]),
        audits: DailyFixtures.member!(ctx.admin, "Audits", [log | @reads])
      }
    end

    defp history(person, address, locale \\ "en") do
      {_view, sent} = opened(person, address, locale)
      sent["record_history"] && records(sent["record_history"])
    end

    test "says what changed, from what to what, newest first", ctx do
      assert [changed, created] = history(ctx.admin, at("credentials", ctx.credential.id))
      assert changed["act"] == "Changed"
      assert changed["change"] =~ "Issuer: Board of North → Board of South"
      # The log never holds the number, so nothing tells it.
      assert changed["change"] =~ "Number changed"
      assert created["act"] == "Created"
      assert created["change"] == ""
    end

    test "a day reads as it does on the page, in the reader's language", ctx do
      credential =
        Credentialing.correct_credential!(ctx.credential, %{expires_on: ~D[2031-01-06]}, ctx.as)

      assert [%{"change" => change} | _] = history(ctx.admin, at("credentials", credential.id))
      assert change == "Expires on: Fri 1 Mar 2030 → Mon 6 Jan 2031"

      assert [%{"change" => change} | _] =
               history(ctx.admin, at("credentials", credential.id), "fr")

      assert change =~ ~r/ : ven\. 1 mars 2030 → lun\. 6 janv\. 2031$/
    end

    test "is there for a reader of the log and for nobody else", ctx do
      assert history(ctx.audits, at("credentials", ctx.credential.id))
      refute history(ctx.reader, at("credentials", ctx.credential.id))
    end

    test "a column the reader may not see is in neither the old value nor the new one", ctx do
      assert [%{"change" => change} | _created] =
               history(ctx.sees, at("credentials", ctx.credential.id))

      assert change =~ "Number changed"

      assert [%{"change" => change} | _created] =
               history(ctx.audits, at("credentials", ctx.credential.id))

      assert change == "Issuer: Board of North → Board of South"
    end

    test "names who did it only to one who may read that person", ctx do
      email = to_string(ctx.admin.user.email)
      assert [%{"by" => ^email} | _] = history(ctx.admin, at("credentials", ctx.credential.id))

      assert [%{"by" => "a person"} | _] =
               history(ctx.audits, at("credentials", ctx.credential.id))

      refute text(elem(opened(ctx.audits, at("credentials", ctx.credential.id)), 1)) =~ email
    end

    test "says who did it: a person, the system by its name, or that it is not recorded",
         ctx do
      system = AshEnterprise.Platform.SystemActor.process()

      by_system =
        Credentialing.correct_credential!(ctx.credential, %{issuer: "Board of East"},
          actor: system,
          tenant: ctx.admin.tenant
        )

      Credentialing.correct_credential!(by_system, %{issuer: "Board of West"},
        authorize?: false,
        tenant: ctx.admin.tenant
      )

      email = to_string(ctx.admin.user.email)

      assert [nobody, system_did, person | _created] =
               history(ctx.admin, at("credentials", ctx.credential.id))

      assert nobody["by"] == "Not recorded"
      assert system_did["by"] =~ "the system ("
      assert person["by"] == email
    end

    test "an entry says nothing of a record its reader may not read", ctx do
      blind =
        DailyFixtures.member!(ctx.admin, "Log only", [
          {AshEnterprise.Audit.EventLog, :read, :global}
        ])

      told =
        AshEnterprise.Audit.EventLog
        |> Ash.Query.filter(record_id == ^ctx.credential.id)
        |> Ash.Query.load([:act, :by, :change])
        |> Ash.read!(actor: blind.actor, tenant: blind.tenant)

      assert Enum.map(told, & &1.change) == ["", ""]
      refute inspect(Enum.map(told, &{&1.act, &1.by})) =~ to_string(ctx.admin.user.email)
    end

    test "is in pages, and a create that found the record there is not a second beginning",
         ctx do
      for n <- 1..12,
          do:
            Credentialing.correct_credential!(
              Ash.reload!(ctx.credential, ctx.as),
              %{issuer: "Board #{n}"},
              ctx.as
            )

      assert [%{"change" => "Issuer: Board 11 → Board 12"} | _] =
               rows = history(ctx.admin, at("credentials", ctx.credential.id))

      assert length(rows) == 10

      ada = DailyFixtures.person!(ctx.admin, "ada@example.test", "Ada Park")
      assert %{id: id} = DailyFixtures.person!(ctx.admin, "ada@example.test", "Ada Q. Park")
      assert id == ada.id
      rows = history(ctx.admin, at("people", ada.id))
      assert Enum.map(rows, & &1["act"]) |> Enum.sort() == ["Created", "Recorded again"]
      assert Enum.all?(rows, &(&1["change"] == ""))
      refute text(rows) =~ "Park"
    end

    test "no relationship of a type is called what the history or the sources are" do
      ours = [:history, :sources]

      for %{resource: resource} <- Explore.all(),
          %{name: name} <- Page.relationships(resource).many,
          do: refute(name in ours, inspect(resource))
    end
  end

  describe "names" do
    setup ctx do
      turn_on!(ctx.admin)
      :ok
    end

    test "a record is called by what tells it from others of its type, everywhere", ctx do
      {view, sent} = opened(ctx.sees, at("credentials", ctx.credential.id))
      assert page_title(view) =~ "Licence, Synthia Person, Board of North"
      # The clinician's link says the full name.
      assert text(sent["record"]) =~ "Synthia Person"

      # On the clinician's own page, their credentials are not called by whose they are.
      {view, sent} = opened(ctx.sees, at(Clinician, ctx.clinician.id))
      assert page_title(view) =~ "Synthia Person"

      assert [%{"short_title" => "Licence, Board of North"} = row] =
               records(sent["record_credentials"])

      refute Map.has_key?(row, "title")
      refute text(sent["record_credentials"]) =~ "Synthia"
    end

    test "the details do not say again what the title says", ctx do
      {_view, sent} = opened(ctx.sees, at("credentials", ctx.credential.id))
      said = detail(sent["record"])
      # "Licence, Synthia Person, Board of North": its kind and its issuer are in the title.
      refute Map.has_key?(said, "kind") or Map.has_key?(said, "issuer")
      assert Map.has_key?(said, "expires_on")

      {_view, sent} = opened(ctx.sees, at(Clinician, ctx.clinician.id))
      said = detail(sent["record"])
      refute Map.has_key?(said, "first_name") or Map.has_key?(said, "last_name")
      assert said["job_title"] == "Nurse"
    end

    test "a list on the page leaves out a date its row has no value for", ctx do
      {_view, sent} = opened(ctx.sees, at(Clinician, ctx.clinician.id))
      [row] = records(sent["record_credentials"])
      # The credential is pending: it has not been activated.
      assert is_nil(row["activated_at"])

      %{"components" => components} =
        Enum.find_value(sent["record_credentials"], & &1["createSurface"])

      grid = Enum.find(components, &(&1["component"] == "dataGrid"))

      assert %{"hideEmpty" => true} = Enum.find(grid["columns"], &(&1["path"] == "activated_at"))
      refute Enum.find(grid["columns"], &(&1["path"] == "short_title"))["hideEmpty"]
    end

    test "a decision named by its key is called by its document's name", ctx do
      xml = File.read!("priv/dmn/access_request_risk.dmn")

      for {name, called} <- [{"access.risk", "Access request risk"}, {"Risk", "Risk"}] do
        key = "access.risk.#{System.unique_integer([:positive])}"
        name = if name == "access.risk", do: key, else: name

        definition =
          AshEnterprise.Decisions.Definition.create!(%{key: key, name: name, xml: xml}, ctx.as)

        assert definition.name == called

        {view, _sent} = opened(ctx.admin, at(AshEnterprise.Decisions.Definition, definition.id))
        assert page_title(view) =~ called
      end
    end

    test "two credentials of one kind are told apart by who issued them, never by the number",
         ctx do
      other =
        Credentialing.record_credential!(
          %{
            kind: :licence,
            number: "SYN-OTHER",
            issuer: "Board of South",
            clinician_id: ctx.clinician.id
          },
          ctx.as
        )

      for person <- [ctx.sees, ctx.reader],
          {credential, name} <- [
            {ctx.credential, "Licence, Synthia Person, Board of North"},
            {other, "Licence, Synthia Person, Board of South"}
          ] do
        {view, _sent} = opened(person, at("credentials", credential.id))
        assert page_title(view) =~ name
      end

      {_view, sent} = opened(ctx.reader, at(Clinician, ctx.clinician.id))

      assert sent["record_credentials"]
             |> records()
             |> Enum.map(& &1["short_title"])
             |> Enum.sort() ==
               ["Licence, Board of North", "Licence, Board of South"]

      refute text(sent) =~ "SYN-"
    end

    test "two types of one name each say which part they belong to" do
      alias AshEnterprise.Explore.Labels

      assert Labels.type_name(AshEnterprise.Bpmn.Definition) == "Definition (Processes)"
      assert Labels.type_name(AshEnterprise.Decisions.Definition) == "Definition (Decisions)"
      assert Labels.type(AshEnterprise.Bpmn.Definition, "fr") == "Définition (Processus)"
      assert Labels.type(AshEnterprise.Decisions.Definition, "fr") == "Définition (Décisions)"
      # A façade is the one that says so beside a type of this application's own.
      assert Labels.type_name(AshEnterprise.Accounts.User) == "User"
      assert Labels.type_name(AshEnterprise.Legacy.User) == "User (Legacy)"
      assert Labels.type_name(Credential) == "Credential"
    end

    test "in French, the name is the same name", ctx do
      {view, _sent} = opened(ctx.sees, at("credentials", ctx.credential.id), "fr")
      assert page_title(view) =~ "Licence, Synthia Person, Board of North · Justificatif"
    end

    test "a part of a name the reader may not read is in no name, title or link", ctx do
      blind =
        DailyFixtures.member!(ctx.admin, "Credentials only", [{Credential, :read, :global}])

      {view, sent} = opened(blind, at("credentials", ctx.credential.id))
      assert page_title(view) =~ "Licence"
      refute page_title(view) =~ "Synthia"
      refute text(sent) =~ "Synthia"
      refute render(view) =~ "Synthia"
    end
  end

  describe "marks" do
    setup ctx do
      turn_on!(ctx.admin)
      :ok
    end

    defp process!(ctx, key) do
      AshEnterprise.Bpmn.Definition.create!(
        %{key: key, name: "Intake #{key}", xml: File.read!("priv/bpmn/morning_brief.bpmn")},
        ctx.as
      )
    end

    test "a version says whether it is in force, as a mark beside its status", ctx do
      draft = process!(ctx, "intake.a")
      published = ctx |> process!("intake.b") |> AshEnterprise.Bpmn.Definition.publish!(ctx.as)

      for {definition, mark} <- [{draft, "proposed"}, {published, "admitted"}] do
        {_view, sent} = opened(ctx.admin, at(AshEnterprise.Bpmn.Definition, definition.id))

        assert %{"status" => _status, "_mark_status" => %{"mark" => ^mark}} =
                 detail(sent["record"])

        # The status is read in the details, beside its mark, and not as the header's tag.
        assert %{"header" => %{"tags" => []}} = root(sent["record"])
        # A decision is a definition too: the type says which.
        assert %{"eyebrow" => "Definition (Processes)"} = root(sent["record"])
      end
    end

    test "a status that says nothing of force has no mark", ctx do
      {_view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id))
      refute text(sent["record"]) =~ "_mark_"
    end
  end

  describe "the sources" do
    setup ctx do
      turn_on!(ctx.admin)
      ada = DailyFixtures.person!(ctx.admin, "ada@example.test", "Ada Park")
      other = DailyFixtures.person!(ctx.admin, "bo@example.test", "Bo Lind")

      for {golden, external_id} <- [{ada, "U-ada"}, {other, "U-bo"}] do
        AshEnterprise.Mdm.SourceIdentity
        |> Ash.Changeset.for_create(
          :open,
          %{
            source: :slack,
            stream: :users,
            external_id: external_id,
            golden_resource: "AshEnterprise.Canonical.Person",
            golden_id: golden.id,
            asserted_by: :mapping
          },
          tenant: ctx.admin.tenant,
          authorize?: false
        )
        |> Ash.create!()
      end

      Map.put(ctx, :ada, ada)
    end

    test "a golden record lists the identity in each source that points at it, and no other",
         ctx do
      {_view, sent} = opened(ctx.admin, at("people", ctx.ada.id))
      assert [row] = records(sent["record_sources"])
      assert row["external_id"] == "U-ada"
      assert row["source"] == "slack"
      refute Map.has_key?(row, "golden_id")
      refute text(sent["record_sources"]) =~ "U-bo"
    end

    test "a reader who may not read the identities is not told of them", ctx do
      person_only =
        DailyFixtures.member!(ctx.admin, "People only", [
          {"AshEnterprise.Canonical.Person", :read, :basic}
        ])

      ada = DailyFixtures.person!(person_only, "ada.own@example.test", "Ada Own")

      AshEnterprise.Mdm.SourceIdentity
      |> Ash.Changeset.for_create(
        :open,
        %{
          source: :slack,
          stream: :users,
          external_id: "U-own",
          golden_resource: "AshEnterprise.Canonical.Person",
          golden_id: ada.id,
          asserted_by: :mapping
        },
        tenant: ctx.admin.tenant,
        authorize?: false
      )
      |> Ash.create!()

      {_view, sent} = opened(person_only, at("people", ada.id))
      assert sent["record"]
      refute sent["record_sources"]
    end

    test "another organization's identity of the same id is not a source", ctx do
      stranger = DailyFixtures.tenant!()

      AshEnterprise.Mdm.SourceIdentity
      |> Ash.Changeset.for_create(
        :open,
        %{
          source: :slack,
          stream: :users,
          external_id: "U-stranger",
          golden_resource: "AshEnterprise.Canonical.Person",
          golden_id: ctx.ada.id,
          asserted_by: :mapping
        },
        tenant: stranger.tenant,
        authorize?: false
      )
      |> Ash.create!()

      {_view, sent} = opened(ctx.admin, at("people", ctx.ada.id))
      refute text(sent["record_sources"]) =~ "U-stranger"
    end

    test "a record no source points at has no sources", ctx do
      {_view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id))
      refute sent["record_sources"]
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
      assert Map.keys(sent) == ["record", "record_credentials", "record_history"]
      assert text(sent["record_credentials"]) =~ at("credentials", ctx.credential.id)
      assert text(sent["record"]) =~ at(Clinic, ctx.clinic.id)
    end

    test "sits under the page that lists records of its kind, in the reader's language", ctx do
      credentials = AshEnterprise.Surfaces.fetch("credentials")
      crumbs = fn sent -> root(sent["record"])["header"]["breadcrumb"] end

      {_view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id))

      # The header ends the breadcrumb with its title, the record's name.
      assert [%{"label" => list, "href" => href, "live" => "navigate"}] = crumbs.(sent)
      assert {list, href} == {credentials.label, credentials.path}

      # A type with no surface of its own sits on its Explore page.
      {_view, sent} = opened(ctx.admin, at(Clinic, ctx.clinic.id))

      assert [%{"label" => "Clinic", "href" => "/app/explore?type=" <> _}] = crumbs.(sent)

      {_view, sent} = opened(ctx.admin, at("credentials", ctx.credential.id), "fr")
      assert [%{"label" => french}] = crumbs.(sent)

      assert french ==
               Gettext.with_locale(AshEnterpriseWeb.Gettext, "fr", fn ->
                 AshEnterprise.Surfaces.translate(credentials.label)
               end)

      refute french == credentials.label
    end

    test "a list with nothing in it takes no room", ctx do
      alone = Credentialing.register_clinic!("Empty Clinic", ctx.as)
      {_view, sent} = opened(ctx.admin, at(Clinic, alone.id))
      assert Map.keys(sent) == ["record", "record_history"]
      {_view, sent} = opened(ctx.admin, at(Clinic, ctx.clinic.id))
      assert Map.keys(sent) == ["record", "record_clinicians", "record_history"]
    end

    test "a façade record is drawn as any other", _ctx do
      seeded = Seeder.seed_legacy_estate()
      admin = %{user: seeded.user, actor: DailyFixtures.actor(seeded.user)}
      turn_on!(Map.put(admin, :tenant, seeded.organization.id))

      legacy =
        AshEnterprise.Legacy.User
        |> Ash.Query.limit(1)
        |> Ash.read_one!(actor: admin.actor, tenant: seeded.organization.id)

      {view, sent} = opened(admin, at(AshEnterprise.Legacy.User, legacy.id))
      assert text(sent) =~ to_string(legacy.email)
      # It is not one of this application's own users, and its type says so.
      assert page_title(view) =~ "User (Legacy)"
      assert %{"eyebrow" => "User (Legacy)"} = root(sent["record"])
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

    test "a machine's columns are not on it, whatever they are called" do
      columns = fn resource -> Enum.map(Page.columns(resource), & &1.name) end

      for {resource, names} <- [
            {AshEnterprise.BusinessEvents.Ledger, [:hash]},
            {AshEnterprise.Planning.Run, [:session_pid]},
            {AshEnterprise.Signatures.Completion, [:chain_head]},
            # By its constraint: the column takes a digest and no word.
            {AshEnterprise.Quality.CertificationCandidate, [:tree_commit]},
            # By their ending: a key of another system, a place in its pages.
            {AshEnterprise.Canonical.CalendarEvent, [:external_uid]},
            {AshEnterprise.Integration.Slack.ConversationCursor, [:page_cursor]},
            {AshEnterprise.Integration.Gmail.SyncState, [:backfill_page_token]},
            # A trace's context (W3C), for the tracing tools.
            {AshEnterprise.Execution.Run, [:traceparent]},
            # Text no action writes, which the system fills in: the format's version and type.
            {AshEnterprise.Automation.Occurrence, [:specversion, :datacontenttype]}
          ],
          name <- names do
        assert Ash.Resource.Info.public_attribute(resource, name)
        refute name in columns.(resource)
      end

      assert :policy_key in columns.(AshEnterprise.Compliance.Policy)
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
