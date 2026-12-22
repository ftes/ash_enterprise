defmodule AshEnterpriseWeb.A2ui.ValueReceiptsTest do
  @moduledoc """
  Where a value came from, opened beside the value (ADR 0078): the golden records'
  name, email and score, and the steward queue's score, each have a button that opens
  the value's receipt, and the Why page opens the same receipt from an address. Offered
  only behind `ont_steward_why`, and only while `ont_why` opens the Why page; a flag
  offers a button and authorizes nothing.

  What must not happen comes first: a button with either flag off, a receipt opened from
  an address for a person who may not read the record, one refusal told from another.

  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Mdm.TestSupport,
    only: [staged_candidate!: 4, draft_host_mapping!: 2, activate_host_mapping!: 3]

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1, member!: 3, actor: 1]
  import Phoenix.LiveViewTest

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Flags
  alias AshEnterprise.Mdm.{ImportBatch, MatchCandidate, MatchRuleSet, StagedRecord}
  alias AshEnterprise.Provenance
  alias AshEnterpriseWeb.A2ui.{MdmGoldenUI, MdmStewardUI, WhyUI}

  setup do
    admin = tenant!()

    steward =
      member!(admin, "Steward", [
        {MatchCandidate, :read, :global},
        {StagedRecord, :read, :global},
        {ImportBatch, :read, :global},
        {Person, :read, :basic}
      ])

    # A golden the steward owns (Person is owner-only), and a candidate pairing
    # a staged row with it.
    {_theirs, staged, _golden} =
      staged_candidate!(admin.tenant, admin.user, "Ann Dup", "ann.dup@example.test")

    golden =
      Person
      |> Ash.Changeset.for_create(:upsert_from_source, %{
        name: "Ann Golden",
        email: "ann.golden-#{System.unique_integer([:positive])}@example.test",
        owner_id: steward.user.id,
        owning_business_unit_id: steward.user.owning_business_unit_id
      })
      |> Ash.create!(tenant: admin.tenant, authorize?: false)

    candidate =
      MatchCandidate
      |> Ash.Changeset.for_create(:create, %{
        staged_record_id: staged.id,
        golden_resource: "AshEnterprise.Canonical.Person",
        golden_id: golden.id,
        score: Decimal.new("0.72"),
        explanation: %{"email_exact" => %{"c" => "1", "w" => "1.0"}}
      })
      |> Ash.create!(tenant: admin.tenant, authorize?: false)

    %{admin: admin, steward: steward, candidate: candidate, golden: golden}
  end

  # The projector's write path: the upsert states what the source said.
  defp project!(owner, email, name, source, observed_at) do
    Person
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      %{
        email: email,
        name: name,
        statement_source: source,
        statement_observed_at: observed_at,
        owner_id: owner.user.id,
        owning_business_unit_id: owner.user.owning_business_unit_id
      },
      tenant: owner.tenant,
      authorize?: false
    )
    |> Ash.create!(upsert?: true, upsert_identity: :unique_email_bidx, upsert_fields: [])
  end

  defp turn_on!(admin, key),
    do: Flags.set_flag!(key, %{state: :on}, actor: admin.actor, tenant: admin.tenant)

  # The flags are resolved into the person's context once per request: a fresh
  # context sees the rows the test just wrote.
  defp fresh(person), do: %{person | actor: actor(person.user)}

  defp data(ui, selected, person, opts \\ []) do
    person = fresh(person)
    opts = [actor: person.actor, tenant: person.tenant] ++ opts
    state = AshA2ui.Info.context_state_for(ui, selected, opts)

    %{"updateDataModel" => %{"value" => value}} =
      AshA2ui.Info.build_data_model(ui, opts ++ [context_state: state])

    value
  end

  defp golden_detail(person, golden),
    do: get_in(data(MdmGoldenUI, %{"person" => golden.id}, person), ["detail", "person"])

  defp candidate_detail(person, candidate),
    do:
      get_in(data(MdmStewardUI, %{"candidate" => candidate.id}, person), ["detail", "candidate"])

  # The address the button beside a value selects, or nil when there is no button.
  defp offered(detail, field) do
    case Map.fetch!(detail, "_receipt_#{field}") do
      [%{"address" => address}] -> address
      [] -> nil
    end
  end

  # The receipt a page holds once `address` is selected, as it goes to the browser.
  defp receipt(ui, address, person, opts \\ []),
    do: get_in(data(ui, %{"receipt" => address}, person, opts), ["receipt", "provenance"])

  defp address(type, id, field), do: "#{Provenance.base()}/#{type}/#{id}##{field}"

  defp texts(receipt, label),
    do:
      for(
        step <- receipt["steps"],
        %{"label" => ^label, "text" => text} <- step["rows"],
        do: text
      )

  defp sign_in(user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # The receipt a page shows when it is opened at `path`, from the live view.
  defp follow(user, path) do
    {:ok, view, _html} = live(sign_in(user), path)
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    Enum.find_value(
      messages,
      &get_in(&1, ["createSurface", "dataModel", "receipt", "provenance"])
    )
  end

  defp at(path, contexts),
    do: path <> "?" <> Plug.Conn.Query.encode(%{"ctx" => contexts})

  # The assistant's `explain` tool on /mcp, by address: its rows, or [] when it
  # answers only that there is no such value for this reader.
  defp mcp_rows(user, address) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> post("/mcp", %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => "explain", "arguments" => %{"input" => %{"address" => address}}}
    })
    |> json_response(200)
    |> case do
      %{"result" => %{"isError" => false, "content" => [%{"text" => text}]}} ->
        text |> JSON.decode!() |> List.wrap()
    end
  end

  # A candidate scored under an active rule set's batch: a staged row whose
  # address equals the golden's, so the two compared emails share a digest.
  defp scored_candidate!(operator, owner, address) do
    tenant = operator.tenant

    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      %{
        golden_resource: "AshEnterprise.Canonical.Person",
        rules: [
          %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}
        ]
      },
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, authorize?: false)
    |> Ash.update!()

    golden =
      Person
      |> Ash.Changeset.for_create(:upsert_from_source, %{
        name: "Digest Golden",
        email: address,
        owner_id: owner.user.id,
        owning_business_unit_id: owner.user.owning_business_unit_id
      })
      |> Ash.create!(tenant: tenant, authorize?: false)

    {:ok, source_record} =
      AshEnterprise.Mdm.Landing.land_row(
        tenant,
        "acme_contacts",
        %{"Full Name" => "Digest Staged", "Email" => address},
        row_key: "steward-why-#{System.unique_integer([:positive])}"
      )

    mapping = activate_host_mapping!(draft_host_mapping!(tenant, []), tenant, operator.user)

    batch =
      ImportBatch
      |> Ash.Changeset.for_create(:open, %{mapping_id: mapping.id, source_slug: "acme_contacts"},
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!()

    staged =
      StagedRecord
      |> Ash.Changeset.for_create(
        :stage,
        %{
          batch_id: batch.id,
          source_record_id: source_record.id,
          mapped: %{"name" => "Digest Staged", "email" => address}
        },
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!()

    MatchCandidate
    |> Ash.Changeset.for_create(:create, %{
      staged_record_id: staged.id,
      golden_resource: "AshEnterprise.Canonical.Person",
      golden_id: golden.id,
      score: Decimal.new("0.91"),
      explanation: %{"email_exact" => %{"c" => "1", "w" => "1.0"}}
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp digests(texts) do
    for text <- texts,
        [_, prefix] <- [Regex.run(~r/keyed digest ([0-9a-f]{8})\)/, text || "")],
        do: prefix
  end

  describe "with a flag off there is no button" do
    test "both off, or one without the other", ctx do
      %{admin: admin, steward: steward, golden: golden, candidate: candidate} = ctx

      call = [actor: admin.actor, tenant: admin.tenant]

      for on <- [[], ["ont_steward_why"], ["ont_why"]] do
        for key <- on, do: turn_on!(admin, key)

        detail = golden_detail(steward, golden)
        assert offered(detail, "name") == nil
        assert offered(detail, "email") == nil
        assert offered(candidate_detail(steward, candidate), "shown_score") == nil

        for key <- on, do: key |> Flags.get_flag!(call) |> Flags.turn_off_flag!(call)
      end
    end

    test "and an address in the URL opens nothing while the Why page is closed", %{
      admin: admin,
      steward: steward,
      golden: golden
    } do
      address = address("person", golden.id, "name")
      closed = receipt(MdmGoldenUI, address, steward)
      assert closed["status"] == "failed"

      turn_on!(admin, "ont_why")
      assert receipt(MdmGoldenUI, address, steward)["status"] != "failed"
      refute inspect(closed) =~ "Ann Golden"
    end
  end

  describe "with both flags on" do
    setup %{admin: admin} do
      turn_on!(admin, "ont_why")
      turn_on!(admin, "ont_steward_why")
      :ok
    end

    test "on no page does an address open a record the person may not read", ctx do
      %{admin: admin, golden: golden, candidate: candidate} = ctx
      outsider = member!(admin, "Outsider", [{StagedRecord, :read, :global}])
      elsewhere = tenant!()
      turn_on!(elsewhere, "ont_why")
      other = member!(elsewhere, "Other tenant", [{MatchCandidate, :read, :global}])

      asked = [
        address("person", golden.id, "name"),
        address("match_candidate", candidate.id, "score"),
        address("match_candidate", Ash.UUID.generate(), "score"),
        address("finding", Ash.UUID.generate(), "status"),
        address("no_such_type", golden.id, "name"),
        "not an address"
      ]

      answers =
        for ui <- [MdmGoldenUI, MdmStewardUI, WhyUI],
            person <- [outsider, other],
            address <- asked do
          assert %{"address" => ^address} = receipt = receipt(ui, address, person)
          Map.delete(receipt, "address")
        end

      # One answer, whatever the reason.
      assert [%{"status" => "failed"} = refusal] = Enum.uniq(answers)
      refute inspect(refusal) =~ golden.id
    end

    test "the name, the email and the score each offer their own address", %{
      steward: steward,
      golden: golden,
      candidate: candidate
    } do
      detail = golden_detail(steward, golden)
      assert offered(detail, "name") == address("person", golden.id, "name")
      assert offered(detail, "email") == address("person", golden.id, "email")

      assert offered(candidate_detail(steward, candidate), "shown_score") ==
               address("match_candidate", candidate.id, "score")
    end

    test "the same receipt beside the value and on the Why page", %{
      steward: steward,
      golden: golden,
      candidate: candidate
    } do
      for {ui, address} <- [
            {MdmGoldenUI, address("person", golden.id, "name")},
            {MdmStewardUI, address("match_candidate", candidate.id, "score")}
          ] do
        beside = receipt(ui, address, steward)
        assert beside["steps"] != []
        assert beside["status"] != "failed"
        assert beside == receipt(WhyUI, address, steward)
      end
    end

    test "an address in the URL opens the receipt, as the steward", %{
      steward: steward,
      golden: golden
    } do
      address = address("person", golden.id, "name")
      path = at("/app/mdm/golden", %{"person" => golden.id, "receipt" => address})

      assert %{"address" => ^address, "steps" => [_ | _]} = follow(steward.user, path)

      assert %{"address" => ^address, "steps" => [_ | _]} =
               follow(steward.user, at("/app/why", %{"receipt" => address}))
    end

    test "competing statements are listed by source and date, never by value" do
      operator = tenant!(operator?: true)
      turn_on!(operator, "ont_why")

      steward =
        member!(operator, "Golden steward", [
          {Person, :read, :basic},
          {MatchRuleSet, :read, :global},
          {EventLog, :read, :global}
        ])

      email = "competing-#{System.unique_integer([:positive])}@example.test"
      golden = project!(steward, email, "First Statement", "gmail", ~U[2026-01-01 00:00:00Z])
      project!(steward, email, "Second Statement", "slack", ~U[2026-02-01 00:00:00Z])

      receipt = receipt(MdmGoldenUI, address("person", golden.id, "name"), steward)

      assert [competed] =
               receipt |> texts("Summary") |> Enum.filter(&String.starts_with?(&1, "competed:"))

      assert competed =~ ~r/gmail|slack/
      refute inspect(receipt) =~ "First Statement" and inspect(receipt) =~ "Second Statement"
    end

    test "a receipt is in the reader's language", %{steward: steward, golden: golden} do
      address = address("person", golden.id, "name")
      english = receipt(MdmGoldenUI, address, steward)
      french = receipt(MdmGoldenUI, address, steward, locale: "fr")

      titles = fn receipt -> Enum.map(receipt["steps"], & &1["title"]) end
      assert length(titles.(english)) == length(titles.(french))
      assert titles.(english) != titles.(french)
    end

    test "a compared value shows its keyed digest's prefix, the same on the page and on /mcp" do
      operator = tenant!(operator?: true)
      turn_on!(operator, "ont_why")

      steward =
        member!(operator, "Digest steward", [
          {MatchCandidate, :read, :global},
          {StagedRecord, :read, :global},
          {ImportBatch, :read, :global},
          {MatchRuleSet, :read, :global},
          {Person, :read, :basic}
        ])

      email = "digest-#{System.unique_integer([:positive])}@example.test"
      candidate = scored_candidate!(operator, steward, email)
      address = address("match_candidate", candidate.id, "score")

      page = receipt(MdmStewardUI, address, steward)
      mcp = mcp_rows(steward.user, address)

      # One prefix per side for the one rule, equal because the addresses are.
      assert [prefix, prefix] = page |> texts("Summary") |> digests()
      assert [prefix, prefix] == mcp |> Enum.map(& &1["from"]) |> digests()

      for answer <- [page, mcp] do
        refute inspect(answer, limit: :infinity) =~ email
        refute inspect(answer, limit: :infinity) =~ ~r/[0-9a-f]{64}/
      end

      # Someone who may not read the candidate sees no digest at all.
      outsider = member!(operator, "Digest outsider", [{Person, :read, :basic}])
      assert receipt(MdmStewardUI, address, outsider)["status"] == "failed"
      refute inspect(mcp_rows(outsider.user, address)) =~ "keyed digest"
    end
  end
end
