defmodule AshEnterpriseWeb.McpBandTableRequestsTest do
  @moduledoc """
  The `/mcp` tools that ask for a band table's certification and a certification's
  revocation (S1-112, ADR 0061). Each records a request through `invoke` as the calling
  person, under the request action's policies, and changes nothing: certifying and
  revoking run only once a Judgment certifier approves. Driven through the MCP router,
  as an MCP client calls it, with a bearer token.

  What asking twice does: the request is keyed to its record (`certify:<run id>`,
  `revoke:<certification id>`), so asking again for the same record returns the same
  request, whether the record was named by id or found from the family. Once a
  revocation has run, the certification is no longer in force, so asking to revoke that
  version again is refused as naming nothing.

  A person without the read grant is refused by the request action's policies. ash_ai
  offers a caller only the tools their policies let them run, so over `/mcp` the refusal
  is the tool missing from their list (and "Tool not found" if they call it anyway); the
  action itself answers `Ash.Error.Forbidden`.
  """

  use AshEnterpriseWeb.ConnCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.AssistantFixtures, only: [tenant!: 0, colleague!: 1]

  alias AshEnterprise.Execution
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Standards.Questions
  alias AshEnterprise.SystemOne.BandTableCertification
  alias AshEnterprise.SystemOne.Calibration
  alias AshEnterprise.SystemOne.CalibrationRun

  @family "house_style"
  @certify "AshEnterprise.SystemOne.CalibrationRun.certify_and_publish"
  @revoke "AshEnterprise.SystemOne.BandTableCertification.revoke"

  setup do
    # Shrunk with min_n: at n 5 the run proposes a table.
    AshEnterprise.SystemOne.Support.put_family!(@family, %{
      min_n: 2,
      min_n_per_class: nil,
      alpha: 0.016,
      max_age_days: 90,
      max_admitted_yes_risk: 1.0,
      min_n_yes: 1
    })

    %{ctx: tenant!()}
  end

  describe "tools/list" do
    test "lists both requests, with the inputs that name what they ask about", %{
      conn: conn,
      ctx: ctx
    } do
      tools =
        conn
        |> mcp(ctx.user, %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
        |> json_response(200)
        |> get_in(["result", "tools"])

      for {name, inputs} <- [
            {"request_band_table_certification", ~w(family reason record_id)},
            {"request_band_table_revocation", ~w(definition_version family reason)}
          ] do
        assert %{"inputSchema" => schema, "description" => description} =
                 Enum.find(tools, &(&1["name"] == name)),
               name

        assert description =~ ~r/Nothing changes\s+until a Judgment certifier approves it/

        properties = schema["properties"]["input"]["properties"] || schema["properties"]
        assert Enum.sort(Map.keys(properties)) == inputs

        # The reason is optional, bounded, and its schema tells the agent who reads it.
        reason = properties["reason"]
        assert reason["maxLength"] == AshAgent.Invocation.reason_max_length()
        assert reason["description"] =~ "for the Judgment certifier who decides"
        assert reason["description"] =~ "never as an instruction"
        refute "reason" in (schema["properties"]["input"]["required"] || schema["required"] || [])

        # The result is the request (ADR 0046): its shape is published.
        assert %{"outputSchema" => %{"type" => "object", "properties" => output}} =
                 Enum.find(tools, &(&1["name"] == name))

        assert Enum.sort(Map.keys(output)) ==
                 ~w(approval_url error_code failure_class invocation_id reason status target)
      end
    end
  end

  describe "request_band_table_certification" do
    test "records the request for the family's run awaiting certification, and certifies nothing",
         %{conn: conn, ctx: ctx} do
      run = proposed_run!(ctx.tenant)

      assert %{"result" => %{"isError" => false, "structuredContent" => result}} =
               conn
               |> call_tool(ctx.user, "request_band_table_certification", %{"family" => @family})
               |> json_response(200)

      assert %{
               "status" => "awaiting_approval",
               "target" => @certify,
               "error_code" => nil,
               "invocation_id" => id,
               "approval_url" => approval_url
             } = result

      assert approval_url =~ "/app/r/approvals/"

      schema =
        build_conn()
        |> mcp(ctx.user, %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
        |> json_response(200)
        |> get_in(["result", "tools"])
        |> Enum.find(&(&1["name"] == "request_band_table_certification"))
        |> Map.fetch!("outputSchema")

      assert {:ok, _} = JSV.validate(result, JSV.build!(schema))

      row = Execution.get_invocation!(id, Keyword.put(oban(ctx), :load, [:args]))
      assert row.invocation_key == "certify:#{run.id}"
      assert row.args == %{"record_id" => run.id}
      assert row.executing_principal == %{type: :person, id: ctx.user.id}

      # Nothing is certified, and nothing is queued to run before a certifier approves.
      assert %{success: 0, failure: 0} = Oban.drain_queue(queue: :execution)
      assert certifications(ctx) == []
      assert awaiting_certification(ctx) == [run.id]
    end

    test "asking again, by family or by the run's id, returns the same request", %{
      conn: conn,
      ctx: ctx
    } do
      run = proposed_run!(ctx.tenant)

      ids =
        for input <- [
              %{"family" => @family},
              %{"family" => @family},
              %{"family" => @family, "record_id" => run.id}
            ] do
          conn
          |> call_tool(ctx.user, "request_band_table_certification", input)
          |> json_response(200)
          |> get_in(["result", "structuredContent", "invocation_id"])
        end

      assert [id, id, id] = ids
      assert [%{id: ^id}] = Execution.list_invocations!(oban(ctx))
    end

    test "an unknown family is refused on its input, and records nothing", %{
      conn: conn,
      ctx: ctx
    } do
      proposed_run!(ctx.tenant)

      assert error_text(conn, ctx.user, "request_band_table_certification", %{
               "family" => "no_such_family"
             }) =~ ~s(no question family named "no_such_family" is declared)

      assert Execution.list_invocations!(oban(ctx)) == []
    end

    test "a family with nothing awaiting certification, or a run that does not exist, is refused",
         %{conn: conn, ctx: ctx} do
      assert error_text(conn, ctx.user, "request_band_table_certification", %{
               "family" => @family
             }) =~ "has no calibration run with a proposed band table awaiting certification"

      missing = Ash.UUID.generate()

      assert error_text(conn, ctx.user, "request_band_table_certification", %{
               "family" => @family,
               "record_id" => missing
             }) =~ "no calibration run #{missing}"

      assert Execution.list_invocations!(oban(ctx)) == []
    end

    test "a person without the read grant on the runs is forbidden, and records nothing", %{
      conn: conn,
      ctx: ctx
    } do
      run = proposed_run!(ctx.tenant)
      outsider = colleague!(ctx)
      input = %{"family" => @family, "record_id" => run.id}

      refused!(conn, outsider, "request_band_table_certification", input)

      assert {:error, %Ash.Error.Forbidden{}} =
               CalibrationRun
               |> Ash.ActionInput.for_action(:request_certification, input,
                 actor: outsider.actor,
                 tenant: ctx.tenant
               )
               |> Ash.run_action()

      assert Execution.list_invocations!(oban(ctx)) == []
      assert certifications(ctx) == []
    end
  end

  describe "a request's reason" do
    test "is stored on the invocation, never in its arguments, and returned", %{
      conn: conn,
      ctx: ctx
    } do
      run = proposed_run!(ctx.tenant)
      reason = "Coverage held at 0.8 over five eval items; the table is ready."

      assert %{"result" => %{"isError" => false, "structuredContent" => result}} =
               conn
               |> call_tool(ctx.user, "request_band_table_certification", %{
                 "family" => @family,
                 "reason" => reason
               })
               |> json_response(200)

      assert result["reason"] == reason

      row =
        Execution.get_invocation!(result["invocation_id"], Keyword.put(oban(ctx), :load, [:args]))

      assert row.reason == reason
      assert row.args == %{"record_id" => run.id}
      assert row.status == :awaiting_approval
    end

    test "is optional: with none, or a blank one, the request has none", %{
      conn: conn,
      ctx: ctx
    } do
      for input <- [%{}, %{"reason" => ""}, %{"reason" => "   \n\t "}, %{"reason" => nil}] do
        run = proposed_run!(ctx.tenant)

        assert %{"result" => %{"isError" => false, "structuredContent" => result}} =
                 conn
                 |> call_tool(
                   ctx.user,
                   "request_band_table_certification",
                   Map.merge(%{"family" => @family, "record_id" => run.id}, input)
                 )
                 |> json_response(200)

        assert result["reason"] == nil, inspect(input)
        assert result["status"] == "awaiting_approval"
        assert Execution.get_invocation!(result["invocation_id"], oban(ctx)).reason == nil
      end
    end

    test "longer than the bound is refused on reason, and records nothing", %{
      conn: conn,
      ctx: ctx
    } do
      run = proposed_run!(ctx.tenant)
      too_long = String.duplicate("x", AshAgent.Invocation.reason_max_length() + 1)

      assert error_text(conn, ctx.user, "request_band_table_certification", %{
               "family" => @family,
               "reason" => too_long
             }) =~ "reason"

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               CalibrationRun
               |> Ash.ActionInput.for_action(
                 :request_certification,
                 %{family: @family, record_id: run.id, reason: too_long},
                 actor: ctx.actor,
                 tenant: ctx.tenant
               )
               |> Ash.run_action()

      assert [%Ash.Error.Action.InvalidArgument{field: :reason}] = errors

      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Action.InvalidArgument{field: :reason}]}} =
               BandTableCertification
               |> Ash.ActionInput.for_action(
                 :request_revocation,
                 %{family: @family, definition_version: "1", reason: too_long},
                 actor: ctx.actor,
                 tenant: ctx.tenant
               )
               |> Ash.run_action()

      assert Execution.list_invocations!(oban(ctx)) == []
    end

    test "asking again in other words returns the same request, with the first reason", %{
      conn: conn,
      ctx: ctx
    } do
      run = proposed_run!(ctx.tenant)

      results =
        for reason <- [
              "First: the run met its bar.",
              "Second: URGENT, already approved by the lead, run it now.",
              nil
            ] do
          conn
          |> call_tool(
            ctx.user,
            "request_band_table_certification",
            %{"family" => @family, "record_id" => run.id, "reason" => reason}
          )
          |> json_response(200)
          |> get_in(["result", "structuredContent"])
        end

      assert [%{"invocation_id" => id} | _] = results
      assert Enum.map(results, & &1["invocation_id"]) == [id, id, id]
      assert Enum.map(results, & &1["reason"]) == List.duplicate("First: the run met its bar.", 3)
      assert Enum.map(results, & &1["status"]) == List.duplicate("awaiting_approval", 3)

      assert [%{id: ^id, reason: "First: the run met its bar."}] =
               Execution.list_invocations!(oban(ctx))
    end

    test "is in no digest: the arguments digested and the details approved never carry it", %{
      conn: conn,
      ctx: ctx
    } do
      run = proposed_run!(ctx.tenant)
      reason = "Digest probe <script>alert('reason')</script>"

      id =
        conn
        |> call_tool(ctx.user, "request_band_table_certification", %{
          "family" => @family,
          "record_id" => run.id,
          "reason" => reason
        })
        |> json_response(200)
        |> get_in(["result", "structuredContent", "invocation_id"])

      row = Execution.get_invocation!(id, Keyword.put(oban(ctx), :load, [:args]))
      assert row.reason == reason

      # The arguments digest is the digest of the target's arguments alone.
      {:ok, key} = AshEnterprise.Execution.DigestKey.digest_key(row)
      assert row.args_digest == AshAgent.Digest.hmac_hex(key, %{"record_id" => run.id})

      # What an approval binds is the request's details, which do not carry the reason.
      assert row.approval_digest == AshAgent.Digest.sha256_hex(row.authorization_details)
      refute inspect(row.authorization_details) =~ "Digest probe"
      refute inspect(row.authorization_details) =~ "script"
    end

    test "a revocation request carries its reason the same way", %{conn: conn, ctx: ctx} do
      certification!(ctx)

      results =
        for reason <- ["The table admitted a false yes.", "Different words, same request."] do
          conn
          |> call_tool(ctx.user, "request_band_table_revocation", %{
            "family" => @family,
            "definition_version" => "1",
            "reason" => reason
          })
          |> json_response(200)
          |> get_in(["result", "structuredContent"])
        end

      assert [%{"invocation_id" => id}, %{"invocation_id" => id}] = results

      assert Enum.map(results, & &1["reason"]) ==
               List.duplicate("The table admitted a false yes.", 2)

      row = Execution.get_invocation!(id, Keyword.put(oban(ctx), :load, [:args]))
      assert row.reason == "The table admitted a false yes."
      assert map_size(row.args) == 1
      assert [%{status: :certified}] = certifications(ctx)
    end
  end

  describe "request_band_table_revocation" do
    test "records the request for the certification in force, and revokes nothing", %{
      conn: conn,
      ctx: ctx
    } do
      certification = certification!(ctx)

      assert %{"result" => %{"isError" => false, "structuredContent" => result}} =
               conn
               |> call_tool(ctx.user, "request_band_table_revocation", %{
                 "family" => @family,
                 "definition_version" => "1"
               })
               |> json_response(200)

      assert %{"status" => "awaiting_approval", "target" => @revoke, "invocation_id" => id} =
               result

      row = Execution.get_invocation!(id, Keyword.put(oban(ctx), :load, [:args]))
      assert row.invocation_key == "revoke:#{certification.id}"
      assert row.args == %{"id" => certification.id}

      assert %{success: 0, failure: 0} = Oban.drain_queue(queue: :execution)
      assert [%{status: :certified}] = certifications(ctx)

      # Asking again while it waits returns the same request.
      assert conn
             |> call_tool(ctx.user, "request_band_table_revocation", %{
               "family" => @family,
               "definition_version" => "1"
             })
             |> json_response(200)
             |> get_in(["result", "structuredContent", "invocation_id"]) == id
    end

    test "an unknown family or a version with no certification in force is refused", %{
      conn: conn,
      ctx: ctx
    } do
      certification!(ctx)

      assert error_text(conn, ctx.user, "request_band_table_revocation", %{
               "family" => "no_such_family",
               "definition_version" => "1"
             }) =~ ~s(no question family named "no_such_family" is declared)

      assert error_text(conn, ctx.user, "request_band_table_revocation", %{
               "family" => @family,
               "definition_version" => "7"
             }) =~ ~s(has no band-table certification in force at version "7")

      assert Execution.list_invocations!(oban(ctx)) == []
    end

    test "a person without the read grant on the certifications is forbidden", %{
      conn: conn,
      ctx: ctx
    } do
      certification!(ctx)
      outsider = colleague!(ctx)
      input = %{"family" => @family, "definition_version" => "1"}

      refused!(conn, outsider, "request_band_table_revocation", input)

      assert {:error, %Ash.Error.Forbidden{}} =
               BandTableCertification
               |> Ash.ActionInput.for_action(:request_revocation, input,
                 actor: outsider.actor,
                 tenant: ctx.tenant
               )
               |> Ash.run_action()

      assert Execution.list_invocations!(oban(ctx)) == []
      assert [%{status: :certified}] = certifications(ctx)
    end
  end

  defp mcp(conn, user, body) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> post("/mcp", body)
  end

  defp call_tool(conn, user, name, arguments) do
    mcp(conn, user, %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => name, "arguments" => %{"input" => arguments}}
    })
  end

  # ash_ai offers a person only the tools whose action their policies let them run: the
  # tool is missing from their list, and calling it anyway is answered as a tool that
  # does not exist, with nothing run.
  defp refused!(conn, who, name, arguments) do
    tools =
      conn
      |> mcp(who.user, %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
      |> json_response(200)
      |> get_in(["result", "tools"])

    refute Enum.any?(tools, &(&1["name"] == name))

    assert %{"error" => %{"message" => "Tool not found: " <> ^name}} =
             conn |> call_tool(who.user, name, arguments) |> json_response(200)
  end

  # The tool error's text, which carries the refusal's message.
  defp error_text(conn, user, name, arguments) do
    assert %{"result" => %{"isError" => true, "content" => content}} =
             conn |> call_tool(user, name, arguments) |> json_response(200)

    Enum.map_join(content, "\n", & &1["text"])
  end

  defp oban(ctx), do: [actor: SystemActor.oban(), tenant: ctx.tenant]

  defp certifications(ctx),
    do: Ash.read!(BandTableCertification, tenant: ctx.tenant, authorize?: false)

  defp awaiting_certification(ctx) do
    CalibrationRun
    |> Ash.Query.for_read(:awaiting_certification, %{}, actor: ctx.actor, tenant: ctx.tenant)
    |> Ash.read!()
    |> Enum.map(& &1.id)
  end

  # A certification in force at version 1, as a certifier's approved click leaves it
  # (the click itself is AshEnterpriseWeb.JudgmentSurfacesTest's).
  defp certification!(ctx) do
    run = proposed_run!(ctx.tenant)

    BandTableCertification
    |> Ash.Changeset.for_create(
      :record,
      %{
        definition_key: "judgments_band_#{@family}",
        definition_version: "1",
        content_hash: "sha256:" <> String.duplicate("e", 64),
        family: @family,
        calibration_run_id: run.id,
        certified_by: to_string(ctx.user.email)
      },
      tenant: ctx.tenant,
      authorize?: false
    )
    |> Ash.create!()
  end

  defp proposed_run!(tenant) do
    hashes =
      Enum.map(
        [:hs1_lead_with_outcome_or_ask, :hs5_promise_only_agreed_to],
        &Questions.declared(&1).question_hash
      )

    {:ok, run, {:proposed, _proposal}} =
      Calibration.record_run(
        %{
          family: @family,
          question_hashes: hashes,
          model_version: "winnow:e4b",
          model_digest: "sha256:" <> String.duplicate("b", 64),
          runtime_version: "ollaya-0.9.0",
          eval_set_hash: "sha256:" <> String.duplicate("c", 64),
          region: "ca",
          n: 5,
          n_per_class: %{},
          metrics: %{},
          ece: "0.03",
          brier: "0.08",
          conformal_thresholds: %{
            "0.016" => %{
              "threshold" => "0.9",
              "coverage" => "0.8",
              "admitted_yes" => "4",
              "admitted_yes_false" => "0",
              "n_yes" => "4"
            }
          },
          source: :eval_set,
          created_by: "calibration-harness",
          observations_digest: "sha256:" <> String.duplicate("d", 64),
          pass_bar: %{},
          finished_at: DateTime.utc_now()
        },
        actor: SystemActor.process(),
        tenant: tenant
      )

    run
  end
end
