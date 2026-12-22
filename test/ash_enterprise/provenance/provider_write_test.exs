defmodule AshEnterprise.Provenance.ProviderWriteTest do
  @moduledoc """
  A value a provider wrote names the outbound call that returned it (ADR 0078, ADR 0063): the
  credential's registry reference is explained down to the call's own id, the one the call
  carried on its telemetry, and a reader's grants decide whether they learn of it.

  The negative cases come first: no activation, a reference with no recorded call, a reader
  without the credential grants, and an answer that must name nothing the registry said or
  was sent.

  SYNTHETIC data only. The registry is a `Req.Test` stub.
  """

  # async: false. It swaps the transport's application env, which is node-global.
  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [member!: 3, tenant!: 0]
  import AshEnterprise.Test.RegistryActivation

  alias AshEnterprise.Credentialing.{Credential, DemoData, RegistryApi}
  alias AshEnterprise.Credentialing.RegistryApi.Transport
  alias AshEnterprise.Execution
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Explainers.ProviderWrite

  @moduletag evidence: true

  setup do
    previous = Application.get_env(:ash_enterprise, Transport)
    on_exit(fn -> AshEnterprise.Test.RegistryActivation.restore_env(Transport, previous) end)

    admin = tenant!()
    clinic = DemoData.populate(admin.tenant)
    Oban.drain_queue(queue: :execution)
    %{admin: admin, tenant: admin.tenant, clinic: clinic}
  end

  # The registry accepts the activation and answers with its own reference. Returns the agent
  # holding the correlation ids the call's telemetry reported.
  defp accepting_registry! do
    {:ok, seen} = Agent.start_link(fn -> [] end)

    Req.Test.stub(Transport, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(201, ~s({"id": "act-31"}))
    end)

    point_transport!()

    handler = "provider-write-#{System.unique_integer([:positive])}"
    event = AshOperations.Info.telemetry_prefix(RegistryApi) ++ [:stop]

    :telemetry.attach(
      handler,
      event,
      fn _event, _measurements, meta, agent ->
        Agent.update(agent, &[meta.correlation_id | &1])
      end,
      seen
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    seen
  end

  defp activated!(%{tenant: tenant, clinic: clinic}) do
    [credential | _] = clinic.credentials
    row = ready!(clinic, credential, tenant)
    assert %{success: 1} = Oban.drain_queue(queue: :execution)
    assert Execution.get_invocation!(row.id, oban(tenant)).status == :succeeded
    Ash.get!(Credential, credential.id, authorize?: false, tenant: tenant)
  end

  defp explain(reader, tenant, credential) do
    Provenance.explain("#{Provenance.base()}/credential/#{credential.id}#registry_reference",
      actor: reader.actor,
      tenant: tenant
    )
  end

  defp explain_direct(reader, tenant, credential) do
    {:ok, address} =
      AshProvenance.Address.parse(
        "#{Provenance.base()}/credential/#{credential.id}#registry_reference",
        base: Provenance.base()
      )

    ProviderWrite.explain(
      %{
        address: address,
        resource: Credential,
        record: credential,
        field: :registry_reference,
        value: credential.registry_reference
      },
      %{actor: reader.actor, tenant: tenant, base: Provenance.base(), cache: %{}}
    )
  end

  defp call_steps(explanation) do
    Enum.filter(
      explanation.steps,
      &(is_binary(&1.activity) and String.starts_with?(&1.activity, "operation_call:"))
    )
  end

  describe "no call to name" do
    test "a credential nobody activated has no reference and no call step", ctx do
      [credential | _] = ctx.clinic.credentials
      assert is_nil(credential.registry_call_id)
      assert :pass = explain_direct(ctx.admin, ctx.tenant, credential)

      assert {:ok, %{explanation: explanation}} = explain(ctx.admin, ctx.tenant, credential)
      assert call_steps(explanation) == []
    end

    test "a reference with no recorded call passes to the generic explainers, which name the write",
         ctx do
      accepting_registry!()
      activated = activated!(ctx)

      older = %{activated | registry_call_id: nil}
      assert :pass = explain_direct(ctx.admin, ctx.tenant, older)
    end

    test "the call id is never taken from anything but the credential's own column", ctx do
      accepting_registry!()
      activated = activated!(ctx)

      # A value that is not a UUID names no call.
      assert :pass = explain_direct(ctx.admin, ctx.tenant, %{activated | registry_call_id: "x"})
    end

    test "a reader without the credential grants learns nothing of the call", ctx do
      accepting_registry!()
      activated = activated!(ctx)
      reader = member!(ctx.admin, "No credentials", [])

      result = explain(reader, ctx.tenant, activated)
      refute inspect(result) =~ activated.registry_call_id
      refute inspect(result) =~ "credential_registry"
    end
  end

  describe "a reader who may not read the audit log" do
    test "gets the call and the record's own columns, never the event", ctx do
      accepting_registry!()
      activated = activated!(ctx)

      # The coordinator asked for the activation and reads the credential, not the audit log.
      coordinator = as_person(ctx.clinic.coordinator, ctx.tenant)
      reader = %{actor: coordinator[:actor]}

      assert {:ok, %{explanation: explanation}} = explain(reader, ctx.tenant, activated)
      assert [call] = call_steps(explanation)

      # The context is the audit event's to say: not readable here, so not recorded, never live.
      assert call.execution_context == nil

      refute Enum.any?(
               explanation.steps,
               &(is_binary(&1.activity) and String.starts_with?(&1.activity, "audit_event:"))
             )
    end
  end

  describe "an activation's reference" do
    test "names the call that returned it, by the id the call carried", ctx do
      seen = accepting_registry!()
      activated = activated!(ctx)

      # One call went out, and the credential recorded its own id.
      assert [call_id] = Agent.get(seen, & &1)
      assert activated.registry_call_id == call_id
      assert activated.registry_reference == "act-31"

      assert {:ok, %{explanation: explanation}} = explain(ctx.admin, ctx.tenant, activated)
      assert [step] = call_steps(explanation)
      assert step.activity == "operation_call:" <> call_id
      assert step.relation == :was_generated_by
      assert step.summary =~ "credential_registry activate call"
      assert step.value == {:value, "act-31"}

      # The write that recorded it was stamped live work, and the call takes that context.
      assert step.execution_context == :live

      # The write that recorded it follows, as the audit explainer reports it.
      assert Enum.any?(
               explanation.steps,
               &(&1.activity != step.activity and &1.relation == :was_generated_by)
             )
    end

    test "carries nothing the registry was sent or said", ctx do
      accepting_registry!()
      activated = activated!(ctx)

      {:ok, %{explanation: explanation}} = explain(ctx.admin, ctx.tenant, activated)
      shown = inspect(explanation)

      refute shown =~ activated.number
      refute shown =~ RegistryApi.reference(ctx.tenant, activated.id)
    end
  end
end
