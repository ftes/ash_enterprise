defmodule AshEnterpriseWeb.McpExplainTest do
  @moduledoc """
  The assistant's `explain` tool on `/mcp`, given the address of a value (ADR 0078):
  it answers what `AshEnterprise.Provenance.explain/2` answers, as rows, behind the
  `ont_why` flag, and never carries the value itself. What must not happen comes
  first: the flag off, a reader told more than the code interface tells them, a value
  in a row, an unreadable subject told apart from a missing one, the record form
  of the tool opening for a caller that is not an agent run, and a person named to a
  caller with no in-zone agent run (ADR 0078's 2026-11-30 amendment).

  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3, actor: 1]

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Flags
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Why
  alias AshEnterprise.Test.AssistantFixtures, as: F

  @title "SYNTHETIC-TITLE the sentence only the page may show"

  setup do
    admin = tenant!()

    reader =
      member!(admin, "Reader", [
        {Task, :read, :basic},
        {EventLog, :read, :global},
        {User, :read, :global}
      ])

    outsider = member!(admin, "Outsider", [{EventLog, :read, :global}, {User, :read, :global}])
    # Action items are owner-only: the reader asks about their own.
    task = Task.capture!(@title, %{}, actor: reader.actor, tenant: admin.tenant)

    %{admin: admin, reader: reader, outsider: outsider, task: task}
  end

  defp turn_on!(admin, key \\ "ont_why"),
    do: Flags.set_flag!(key, %{state: :on}, actor: admin.actor, tenant: admin.tenant)

  defp address(task, attribute \\ "title"),
    do: "#{Provenance.base()}/task/#{task.id}##{attribute}"

  defp call_tool(conn, user, arguments) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> post("/mcp", %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => "explain", "arguments" => %{"input" => arguments}}
    })
  end

  # The tool's answer: its rows, or the refusal's text.
  defp answer(conn) do
    case json_response(conn, 200) do
      %{"result" => %{"isError" => false, "content" => [%{"text" => text}]}} ->
        {:rows, JSON.decode!(text)}

      %{"result" => %{"isError" => true} = result} ->
        {:error, JSON.encode!(result)}
    end
  end

  defp rows!({:rows, rows}), do: List.wrap(rows)

  describe "what the tool refuses" do
    test "a flag that is off offers nothing", %{conn: conn, reader: reader, task: task} do
      assert {:error, text} =
               conn |> call_tool(reader.user, %{"address" => address(task)}) |> answer()

      assert text =~ "not turned on"
    end

    test "the flag is only an offer: it gives a reader without the grant nothing", %{
      conn: conn,
      admin: admin,
      outsider: outsider,
      task: task
    } do
      turn_on!(admin)

      rows =
        conn |> call_tool(outsider.user, %{"address" => address(task)}) |> answer() |> rows!()

      # The outsider cannot read the task: the answer is the one for no such value.
      assert [%{"role" => "missing", "missing" => missing}] = rows
      assert missing =~ "that you may read"
    end

    test "an unreadable subject reads as one that does not exist", %{
      conn: conn,
      admin: admin,
      outsider: outsider,
      task: task
    } do
      turn_on!(admin)
      absent = %{task | id: Ash.UUID.generate()}

      unreadable =
        conn |> call_tool(outsider.user, %{"address" => address(task)}) |> answer() |> rows!()

      missing =
        build_conn()
        |> call_tool(outsider.user, %{"address" => address(absent)})
        |> answer()
        |> rows!()

      strip = fn [%{"missing" => text}] ->
        String.replace(text, ~r/task\/[0-9a-f-]{36}/, "task/ID")
      end

      assert strip.(unreadable) == strip.(missing)
    end

    test "a ref and an address together are refused, and neither is the record form", %{
      conn: conn,
      admin: admin,
      reader: reader,
      task: task
    } do
      turn_on!(admin)

      assert {:error, text} =
               conn
               |> call_tool(reader.user, %{
                 "address" => address(task),
                 "ref" => "run:00000000-0000-0000-0000-000000000000"
               })
               |> answer()

      assert text =~ "not both"

      # Neither is the record form of the tool, which an MCP client is refused.
      assert {:error, text} = build_conn() |> call_tool(reader.user, %{}) |> answer()
      assert text =~ "Refused"
    end

    test "a record's ref is still the zone gate's: an MCP client is not an agent run", %{
      conn: conn,
      admin: admin,
      reader: reader
    } do
      turn_on!(admin)

      assert {:error, text} =
               conn
               |> call_tool(reader.user, %{"ref" => "run:00000000-0000-0000-0000-000000000000"})
               |> answer()

      assert text =~ "Refused"
    end
  end

  describe "what the tool answers" do
    test "the code interface's answer, step for step, and not the value", %{
      conn: conn,
      admin: admin,
      reader: reader,
      task: task
    } do
      turn_on!(admin)

      {:ok, %{explanation: explanation, correlation_ids: correlation_ids}} =
        Provenance.explain(address(task),
          actor: actor(Ash.reload!(reader.user, authorize?: false)),
          tenant: admin.tenant
        )

      expected = Why.rows(explanation, correlation_ids)
      assert Enum.any?(expected, &(&1.relation == :was_generated_by))

      conn = call_tool(conn, reader.user, %{"address" => address(task)})
      body = conn.resp_body
      rows = conn |> answer() |> rows!()

      assert length(rows) == length(expected)

      for {row, want} <- Enum.zip(rows, expected) do
        assert row["kind"] == Atom.to_string(want.relation)
        assert row["meaning"] == want.what
        # The same steps, with every person unnamed: an MCP client is no in-zone run.
        assert row["by"] == unnamed(want[:by])
        assert row["on_behalf_of"] == unnamed(want[:on_behalf_of])
        assert row["at"] == want[:at]
        assert row["summary"] == want[:summary]
        assert row["from"] == want[:from]
        assert row["correlation_id"] == want[:correlation_id]
        refute Map.has_key?(row, "value")
      end

      # The page shows what was set; the tool never does.
      refute body =~ @title
    end
  end

  describe "whom the tool names" do
    setup %{admin: admin, reader: reader} do
      # Action items are owner-only, so the subject is the reader, asking about their own.
      subject = reader
      operator = member!(admin, "Operator #{System.unique_integer([:positive])}", [])

      # The subject's write, made while the operator held the keyboard: the answer has
      # a person in `by` and a person in `on_behalf_of`.
      task =
        Task.capture!("SYNTHETIC-TITLE the impersonated write", %{},
          actor: AshPlatform.Attribution.acting_as(subject.actor, operator.user.id),
          tenant: admin.tenant,
          authorize?: false
        )

      turn_on!(admin)
      %{subject: subject, operator: operator, task: task}
    end

    test "a caller with no in-zone agent run is told only that a person acted", %{
      conn: conn,
      reader: reader,
      subject: subject,
      operator: operator,
      task: task
    } do
      conn = call_tool(conn, reader.user, %{"address" => address(task)})
      body = conn.resp_body
      rows = conn |> answer() |> rows!()

      assert %{"by" => "a person"} = Enum.find(rows, &(&1["kind"] == "was_associated_with"))

      assert %{"by" => "a person", "on_behalf_of" => "a person"} =
               Enum.find(rows, &(&1["kind"] == "acted_on_behalf_of"))

      refute body =~ subject.email
      refute body =~ operator.email
    end

    test "an agent run on the in-zone model is told who acted, for whom", %{
      admin: admin,
      reader: reader,
      subject: subject,
      operator: operator,
      task: task
    } do
      F.in_zone!()

      # The reader's context rebuilt now, as a run's step builds it, so it sees the flag.
      run_as = %{actor: actor(Ash.reload!(reader.user, authorize?: false)), tenant: admin.tenant}
      rows = F.tool!(run_as, :explain, %{address: address(task)})

      associated = Enum.find(rows, &(&1["kind"] == :was_associated_with))
      assert associated["by"] == subject.email

      behalf = Enum.find(rows, &(&1["kind"] == :acted_on_behalf_of))
      assert behalf["by"] == operator.email
      assert behalf["on_behalf_of"] == subject.email
    end
  end

  describe "whom the tool names, for another member's write" do
    # Action items are owner-only, so another member's write is shown on a credential:
    # written by one member while an operator held the keyboard, read by a third.
    setup %{admin: admin} do
      writer = member!(admin, "Writer #{System.unique_integer([:positive])}", [])
      operator = member!(admin, "Operator #{System.unique_integer([:positive])}", [])

      reviewer =
        member!(admin, "Reviewer #{System.unique_integer([:positive])}", [
          {Credential, :read, :global},
          {EventLog, :read, :global},
          {User, :read, :global}
        ])

      as_admin = [actor: admin.actor, tenant: admin.tenant]

      clinic =
        Credentialing.register_clinic!("Whom #{System.unique_integer([:positive])}", as_admin)

      clinician =
        Credentialing.register_clinician!(
          %{
            first_name: "Synthetic",
            last_name: "Person",
            job_title: "Nurse",
            clinic_id: clinic.id
          },
          as_admin
        )

      credential =
        Credential
        |> Ash.Changeset.for_create(
          :record,
          %{
            kind: :licence,
            number: "SYN-#{System.unique_integer([:positive])}",
            expires_on: ~D[2030-01-31],
            clinician_id: clinician.id
          },
          actor: AshPlatform.Attribution.acting_as(writer.actor, operator.user.id),
          tenant: admin.tenant,
          authorize?: false
        )
        |> Ash.create!()

      turn_on!(admin)

      %{
        writer: writer,
        operator: operator,
        reviewer: reviewer,
        address: "#{Provenance.base()}/credential/#{credential.id}#expires_on"
      }
    end

    test "a caller with no in-zone agent run is told only that a person acted", ctx do
      conn = call_tool(ctx.conn, ctx.reviewer.user, %{"address" => ctx.address})
      body = conn.resp_body
      rows = conn |> answer() |> rows!()

      assert %{"by" => "a person"} = Enum.find(rows, &(&1["kind"] == "was_associated_with"))

      assert %{"by" => "a person", "on_behalf_of" => "a person"} =
               Enum.find(rows, &(&1["kind"] == "acted_on_behalf_of"))

      refute body =~ ctx.writer.email
      refute body =~ ctx.operator.email
    end

    test "an agent run on the in-zone model is told who acted, for whom", ctx do
      F.in_zone!()

      run_as = %{
        actor: actor(Ash.reload!(ctx.reviewer.user, authorize?: false)),
        tenant: ctx.admin.tenant
      }

      rows = F.tool!(run_as, :explain, %{address: ctx.address})

      assert Enum.find(rows, &(&1["kind"] == :was_associated_with))["by"] == ctx.writer.email

      behalf = Enum.find(rows, &(&1["kind"] == :acted_on_behalf_of))
      assert behalf["by"] == ctx.operator.email
      assert behalf["on_behalf_of"] == ctx.writer.email
    end
  end

  # A person's label as a caller outside the zone reads it: "a person". A system actor
  # or an automation principal names no person and is kept.
  defp unnamed(nil), do: nil
  defp unnamed(label), do: if(label =~ "@", do: "a person", else: label)
end
