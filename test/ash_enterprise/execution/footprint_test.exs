defmodule AshEnterprise.Execution.FootprintTest do
  @moduledoc """
  The write footprint of governed targets (ADR 0082). Every governed run in the suite is
  watched by the invocation executor and `AshEnterprise.Test.FootprintGate` fails the suite on
  an undeclared write; this file pins what is declared as the application's own machinery.
  """
  use ExUnit.Case, async: true

  alias AshAgent.Effects.Footprint
  alias AshAgent.Invocation.Info
  alias AshEnterprise.Execution

  test "the audit log and the execution journal are the invocation's machinery" do
    machinery = Info.footprint_machinery(Execution.Invocation)

    for resource <- [
          AshEnterprise.Audit.EventLog,
          Execution.Workspace,
          Execution.ToolCall,
          Execution.Checkpoint,
          Execution.Objection
        ] do
      assert resource in machinery
    end
  end

  test "the targets the suite found writing past their own resource declare it" do
    assert %{Execution.Run => [:create, :update]} = Footprint.derive(Execution.Run, :delegate)

    assert %{AshEnterprise.Credentialing.DocumentEvent => [:create]} =
             Footprint.derive(AshEnterprise.Credentialing.Credential, :request_documents)

    assert %{AshEnterprise.SystemOne.BandTableCertification => [:create]} =
             Footprint.derive(AshEnterprise.SystemOne.CalibrationRun, :certify_and_publish)
  end

  test "a footprint reports a write on a resource that is neither declared nor machinery" do
    footprint = Footprint.derive(Execution.Run, :delegate)
    writes = [%{resource: AshEnterprise.Accounts.User, action: :update, type: :update}]

    assert [%{resource: AshEnterprise.Accounts.User}] =
             Footprint.undeclared(
               footprint,
               writes,
               Info.footprint_machinery(Execution.Invocation)
             )

    assert [] =
             Footprint.undeclared(
               footprint,
               [%{resource: Execution.ToolCall, action: :record, type: :create}],
               Info.footprint_machinery(Execution.Invocation)
             )
  end
end
