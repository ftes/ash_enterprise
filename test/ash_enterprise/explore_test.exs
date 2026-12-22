defmodule AshEnterprise.ExploreTest do
  @moduledoc """
  Explore's types and the page it composes for each (`AshEnterprise.Explore`).

  What must not happen comes first, through the surface's own `query` action: a licence
  number the reader may not see found by a filter, a range, a sort, a search, a preset or a
  count; a type they may not read named; another organization's row, a deleted one or an
  erased person found. Each is asked twice, once as somebody who may see it, so that a page
  that finds nothing for anyone does not pass. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Accounts.{ApiKey, Position, Team}
  alias AshEnterprise.AI.ModelCall
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Clinic, Clinician, Credential}
  alias AshEnterprise.Erasure
  alias AshEnterprise.Execution
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Columns, Page}
  alias AshEnterprise.Forecast.ForecastRun
  alias AshEnterprise.Integration.LinkedAccount
  alias AshEnterprise.Security.BreakGlassSession
  alias AshEnterprise.SystemOne.HumanVerdict
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.Authority
  alias AshEnterpriseWeb.A2ui.Host

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @credential inspect(Credential)

  setup do
    admin = DailyFixtures.tenant!()
    opts = [actor: admin.actor, tenant: admin.tenant]
    clinic = Credentialing.register_clinic!("Clinic #{System.unique_integer([:positive])}", opts)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        opts
      )

    for {number, issuer, expires_on} <- [
          {"SYN-A", "Board of North", ~D[2030-03-01]},
          {"SYN-B", "Board of South", ~D[2030-01-01]},
          {"SYN-C", "Board of West", ~D[2030-02-01]}
        ] do
      Credentialing.record_credential!(
        %{
          kind: :licence,
          number: number,
          issuer: issuer,
          expires_on: expires_on,
          clinician_id: clinician.id
        },
        opts
      )
    end

    reads = [{Credential, :read, :global}]

    %{
      admin: admin,
      clinic: clinic,
      clinician: clinician,
      sees: DailyFixtures.member!(admin, "Sees", [{@number_key, :read, :global} | reads]),
      reader: DailyFixtures.member!(admin, "Reader", reads)
    }
  end

  describe "a column the reader may not see" do
    test "is offered to no filter, range, sort or search, and is to one who sees it", ctx do
      for {person, offered?} <- [{ctx.sees, true}, {ctx.reader, false}] do
        number = Enum.find(Columns.for_reader(Credential, person.actor), &(&1.name == :number))
        assert number.open? == offered?

        query = declared_query(@credential, person)
        assert :number in query.search_fields == offered?
        assert :number in query.sortable == offered?
        refute :number in query.filters
        refute :number in query.range_filters
      end
    end

    # A grant on some rows is not a grant to ask about the column: an answer would cover
    # the rows where it is withheld.
    test "is not offered to one who sees it on some rows only", ctx do
      some =
        DailyFixtures.member!(ctx.admin, "Some", [
          {@number_key, :read, :local},
          {Credential, :read, :global}
        ])

      refute :number in declared_query(@credential, some).search_fields
      refute :number in declared_query(@credential, some).sortable
    end

    test "is not found by a search", ctx do
      assert issuers(ctx.sees, %{"search" => "syn-a"}) == ["Board of North"]
      assert issuers(ctx.reader, %{"search" => "syn-a"}) == []
      # The search itself works for them.
      assert issuers(ctx.reader, %{"search" => "north"}) == ["Board of North"]
    end

    test "is refused as a filter, a range and a sort, in the same words for any value", ctx do
      for ask <- [
            &%{"filters" => %{"number" => &1}},
            &%{"ranges" => %{"number" => %{"from" => &1, "to" => ""}}},
            fn _value -> %{"sort" => %{"field" => "number", "dir" => "asc"}} end
          ] do
        real = refusal(ctx.reader, ask.("SYN-A"))
        assert real == refusal(ctx.reader, ask.("NO-SUCH-NUMBER"))
        refute inspect(real) =~ "SYN-"
      end

      assert [_, _, _] =
               issuers(ctx.sees, %{"sort" => %{"field" => "number", "dir" => "desc"}})
    end

    test "is in no row, no option, no count and no order the page starts with", ctx do
      {messages, rows} = opened(@credential, ctx.reader)
      assert length(rows) == 3
      refute JSON.encode!(messages) =~ "SYN-"

      {messages, _rows} = opened(@credential, ctx.sees)
      assert JSON.encode!(messages) =~ "SYN-A"

      assert declared_query(@credential, ctx.reader).default_sort == [created_on: :desc]
    end

    test "is not counted by a search that meets it", ctx do
      assert total(ctx.sees, %{"search" => "syn-"}) == 3
      assert total(ctx.reader, %{"search" => "syn-"}) == 0
    end

    test "a preset of another page is refused", ctx do
      assert {:error, _messages} = ask(@credential, ctx.reader, %{"preset" => "expiring"})
    end

    # The library and the platform's preparation are the second and third guard: were the
    # column offered by mistake, the read would still answer as if it were empty.
    test "answers as if it were empty even on a page that offers it", ctx do
      {:ok, type} = Explore.fetch(@credential, ctx.sees.actor)
      page = Page.build!(type, ctx.sees.actor).surface

      assert {:ok, messages} = query(page, ctx.reader, %{"search" => "syn-a"})
      assert at(messages, "/records") == []

      sorted = query(page, ctx.reader, %{"sort" => %{"field" => "number", "dir" => "asc"}})
      refute inspect(sorted) =~ "SYN-"
    end
  end

  describe "a field with another policy of its own" do
    test "is never one to ask about, whoever reads", ctx do
      refute Columns.open?(LinkedAccount, :connection_id, ctx.admin.actor)
      refute Columns.open?(ForecastRun, :population, ctx.admin.actor)
      assert Columns.open?(LinkedAccount, :provider, ctx.admin.actor)
    end
  end

  describe "a type the reader may not read" do
    test "is absent, and its name answers as one that is no type", ctx do
      readable = Enum.map(Explore.types(ctx.reader.actor), & &1.resource)
      assert Credential in readable

      for resource <- [Clinic, Clinician, Team, AshEnterprise.Accounts.User],
          do: refute(resource in readable)

      # The same question the other way: the administrator may read them.
      assert Clinic in Enum.map(Explore.types(ctx.admin.actor), & &1.resource)

      assert Explore.fetch(inspect(Clinic), ctx.reader.actor) == :error
      assert Explore.fetch("AshEnterprise.No.SuchThing", ctx.reader.actor) == :error
      assert Explore.fetch("Elixir.File", ctx.reader.actor) == :error
      assert Explore.fetch(%{"a" => "b"}, ctx.reader.actor) == :error
    end

    test "is not in the list of types, which says nothing of it", ctx do
      {:ok, types} = Explore.list_types(actor: ctx.reader.actor, tenant: ctx.reader.tenant)

      assert [%{name: "Credential", area: "Credentialing", href: "/app/explore?type=" <> _}] =
               Enum.filter(types, &(&1.id == @credential))

      refute inspect(types) =~ "Clinic"
    end

    test "somebody with no grant is offered what any member may read of their own, and no more",
         ctx do
      nobody = DailyFixtures.member!(ctx.admin, "Nothing", [])

      for %{resource: resource} <- Explore.types(nobody.actor) do
        refute resource in [Credential, Clinic, Clinician, Team, AshEnterprise.Accounts.User]
        # Nothing of anybody else's is in it.
        assert {:ok, []} = Ash.read(resource, actor: nobody.actor, tenant: nobody.tenant)
      end
    end

    test "nobody at all, and a person in no organization, are offered none" do
      assert Explore.types(nil) == []

      stray = DailyFixtures.tenant!()
      outside = AshEnterprise.Security.ActorContext.build(stray.user, tenant: nil)

      actor =
        AshEnterprise.Security.ActorContext.attach(stray.user, %{outside | organization_id: nil})

      assert Explore.types(actor) == []
    end

    # A grant on every row of it, and its only page behind a door that is open to nobody.
    test "a type whose own page has a closed door is absent, whatever the grant", ctx do
      granted = DailyFixtures.member!(ctx.admin, "Granted", [{Position, :read, :global}])
      assert Position in Enum.map(Explore.all(), & &1.resource)

      assert Ash.can?({Position, :read}, granted.actor, tenant: granted.tenant)
      assert Explore.fetch(inspect(Position), granted.actor) == :error
    end

    # Their tables hold every organization's rows, and an administrator holds a grant on them.
    test "a type whose read is not kept to a tenant is absent, an administrator's too", ctx do
      for resource <- [ApiKey, BreakGlassSession, ModelCall] do
        assert Ash.can?({resource, :read}, ctx.admin.actor, tenant: ctx.admin.tenant)
        assert Explore.fetch(inspect(resource), ctx.admin.actor) == :error
      end
    end

    test "nothing outside the platform base is ever a type" do
      for %{resource: resource} <- Explore.all() do
        assert AshPlatform.SystemAttributes in Spark.extensions(resource)
        assert Ash.Policy.Authorizer in Ash.Resource.Info.authorizers(resource)
      end

      keys = Enum.map(Explore.all(), & &1.key)
      refute "AshEnterprise.Accounts.Token" in keys
      refute Enum.any?(keys, &String.starts_with?(&1, "AshCompliance."))
    end
  end

  describe "rows that are not the reader's to find" do
    test "another organization's are not found, listed or counted", ctx do
      other = DailyFixtures.tenant!()
      reader = DailyFixtures.member!(other, "Reader", [{Credential, :read, :global}])

      {_messages, rows} = opened(@credential, reader)
      assert rows == []
      assert issuers(reader, %{"search" => "Board"}) == []
      assert total(reader, %{}) == 0
      assert total(ctx.reader, %{}) == 3
    end

    test "a deleted record is gone", ctx do
      as = [actor: ctx.admin.actor, tenant: ctx.admin.tenant]

      team =
        Ash.create!(
          Team,
          %{name: "Gone Team", owning_business_unit_id: ctx.admin.user.owning_business_unit_id},
          as
        )

      find = &length(rows_of(inspect(Team), &1, %{"search" => "Gone Team"}))

      assert find.(ctx.admin) == 1
      Ash.destroy!(team, as)
      assert find.(ctx.admin) == 0
    end

    test "an erased person is not found by their name" do
      operator = DailyFixtures.tenant!(operator?: true)
      address = "explore-#{System.unique_integer([:positive])}@erase.synthetic.test"
      DailyFixtures.person!(operator, address, "Erasable Explorer")
      find = fn -> length(rows_of(inspect(Person), operator, %{"search" => "Erasable"})) end

      assert find.() == 1

      {:ok, _erased} =
        Erasure.erase_person(address, address, "test",
          actor: operator.actor,
          tenant: operator.tenant
        )

      assert find.() == 0
      {messages, _rows} = opened(inspect(Person), operator)
      refute JSON.encode!(messages) =~ "Erasable"
      refute JSON.encode!(messages) =~ address
    end
  end

  describe "bulk actions" do
    @target "AshEnterprise.Test.Execution.ClinicNote.record_approved"

    test "are the ones the type's own page offers, and only those", ctx do
      assert bulk_actions(inspect(LinkedAccount), ctx.admin) == [:sync_now]
      assert bulk_actions(inspect(HumanTask), ctx.admin) == [:approve, :reject]
      assert bulk_actions(@credential, ctx.admin) == []
    end

    test "are ticked in the grid the type would have without them", ctx do
      {messages, _rows} = opened(inspect(HumanTask), ctx.admin)
      assert %{"bulkSelect" => %{"path" => _, "label" => _}} = grid(messages)

      # All its columns, where the list named the first and wrote the rest under it.
      names = for column <- Columns.all(HumanTask), do: Atom.to_string(column.name)
      assert Enum.map(grid(messages)["columns"], & &1["path"]) == names

      {messages, _rows} = opened(@credential, ctx.admin)
      refute Map.has_key?(grid(messages), "bulkSelect")
    end

    test "authorize each record again: what the reader may not decide is refused, the rest go",
         ctx do
      nurse = Authority.note_keeper!(ctx.admin, :basic)
      lead = DailyFixtures.member!(ctx.admin, "Clinic lead", [])
      theirs = for _ <- 1..2, do: request!(nurse)
      # The lead's own request: they may not decide it, and may read it.
      own = request!(lead)
      # Candidacy is worked out when the context is built.
      lead = %{lead | actor: DailyFixtures.actor(lead.user)}

      message =
        A2uiMessage.ash_action("explore", "bulk_invoke", %{
          "action" => "approve",
          "component" => "table",
          "records" => for(task <- [own | theirs], do: %{"id" => task.id, "_selected" => true}),
          "values" => %{"comment" => "Read both."}
        })

      assert {:ok, messages} = Host.act(page(inspect(HumanTask), lead), message, opts(lead))
      assert %{"ok" => 2, "refused" => 1, "failed" => 0} = at(messages, "/bulk/table/result")

      assert Enum.map(theirs, &status/1) == [:completed, :completed]
      assert status(own) == :open
    end
  end

  describe "the page of a type" do
    test "draws a column whose name ends in a question mark, and takes a question of it", ctx do
      key = inspect(HumanVerdict)
      {messages, _rows} = opened(key, ctx.admin)
      assert "blind?" in Enum.map(grid(messages)["columns"], & &1["path"])

      assert {:ok, _messages} = ask(key, ctx.admin, %{"filters" => %{"blind?" => "true"}})
      assert {:error, _messages} = ask(key, ctx.admin, %{"filters" => %{"sighted?" => "true"}})
    end

    test "opens for every type an administrator may read, and asks once for its rows", ctx do
      types = Explore.types(ctx.admin.actor)
      assert length(types) > 50

      for type <- types do
        {messages, _rows} = opened(type.key, ctx.admin)
        assert [%{"createSurface" => _} | _] = messages, type.key
      end
    end

    test "reads no more for many rows than for one", ctx do
      one = queries(fn -> opened(inspect(Clinician), ctx.admin) end)

      for n <- 1..20 do
        Credentialing.register_clinician!(
          %{
            first_name: "Many",
            last_name: "Number #{n}",
            job_title: "Nurse",
            clinic_id: ctx.clinic.id
          },
          actor: ctx.admin.actor,
          tenant: ctx.admin.tenant
        )
      end

      assert queries(fn -> opened(inspect(Clinician), ctx.admin) end) == one
    end
  end

  # The grid of records on a page as it first opens.
  defp grid([%{"createSurface" => %{"components" => components}} | _rest]),
    do: Enum.find(components, &(&1["component"] == "dataGrid"))

  defp bulk_actions(key, person),
    do: AshA2ui.ResolvedView.resolve(page(key, person), []).bulk_actions

  defp request!(person) do
    {:ok, %{status: :awaiting_approval} = row} =
      Execution.invoke(
        @target,
        %{"title" => "Note"},
        %{key: "explore:#{System.unique_integer([:positive])}"},
        opts(person)
      )

    Ash.load!(row, :approval_task, authorize?: false).approval_task
  end

  defp status(task),
    do: Ash.get!(HumanTask, task.id, tenant: task.organization_id, authorize?: false).status

  # --- asking -------------------------------------------------------------------------------

  defp page(key, person) do
    {:ok, type} = Explore.fetch(key, person.actor)
    Page.build!(type, person.actor).surface
  end

  defp opts(person), do: [actor: person.actor, tenant: person.tenant]

  defp declared_query(key, person), do: key |> page(person) |> AshA2ui.Info.queries() |> hd()

  # The page as it first opens, and the rows it was sent.
  defp opened(key, person) do
    messages = AshA2ui.Info.build_surface(page(key, person), opts(person))
    %{"createSurface" => %{"dataModel" => model}} = hd(messages)
    {messages, model["records"]}
  end

  defp ask(key, person, query), do: key |> page(person) |> query(person, query)

  defp query(page, person, query) do
    message =
      A2uiMessage.ash_action("explore", "query", %{"component" => "table", "query" => query})

    Host.act(page, message, opts(person))
  end

  defp at(messages, path) do
    Enum.find_value(messages, fn
      %{"updateDataModel" => %{"path" => ^path, "value" => value}} -> value
      _other -> nil
    end)
  end

  defp rows_of(key, person, query) do
    {:ok, messages} = ask(key, person, query)
    at(messages, "/records")
  end

  defp issuers(person, query),
    do: @credential |> rows_of(person, query) |> Enum.map(& &1["issuer"]) |> Enum.sort()

  defp total(person, query) do
    {:ok, messages} = ask(@credential, person, query)
    at(messages, "/query")["totalCount"]
  end

  # What a refused question is told, without what differs from one call to the next.
  defp refusal(person, query) do
    {:error, messages} = ask(@credential, person, query)

    for %{"updateDataModel" => %{"path" => path, "value" => value}} <- messages,
        do: {path, Map.delete(value, "functionCallId")}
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

    fun.()
    :telemetry.detach(id)
    count(id, 0)
  end

  defp count(id, n) do
    receive do
      ^id -> count(id, n + 1)
    after
      0 -> n
    end
  end
end
