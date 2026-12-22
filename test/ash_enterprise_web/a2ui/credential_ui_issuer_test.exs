defmodule AshEnterpriseWeb.A2ui.CredentialUIIssuerTest do
  @moduledoc """
  The credentialing workspace's Edit form carries the credential's issuing body
  (`Credential.issuer`): it opens with the recorded issuer, and a submit corrects it through
  `Credential.correct` as the editor, one audit row on the credential. A reader who may not
  write the credential changes nothing.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.A2ui.{CredentialUI, Host}

  @issuer "Example Nursing and Midwifery Board"

  setup do
    admin = DailyFixtures.tenant!()
    opts = as(admin)
    clinic = Credentialing.register_clinic!("Issuer #{System.unique_integer([:positive])}", opts)

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        opts
      )

    credential =
      Credentialing.record_credential!(
        %{
          kind: :licence,
          number: "SYN-#{System.unique_integer([:positive])}",
          issuer: @issuer,
          expires_on: ~D[2030-01-31],
          clinician_id: clinician.id
        },
        opts
      )

    %{admin: admin, credential: credential}
  end

  test "a reader who may not write the credential leaves its issuer as it is", ctx do
    reader = DailyFixtures.member!(ctx.admin, "Reviewer", [{Credential, :read, :global}])

    submit(ctx.credential, %{"issuer" => "Someone else"}, as(reader))

    assert %{issuer: @issuer} = stored(ctx)
  end

  test "the Edit form opens with the issuer, and a submit corrects it: one audit row", ctx do
    editor =
      DailyFixtures.member!(ctx.admin, "Editor", [
        {Credential, :read, :global},
        {Credential, :write, :global}
      ])

    {:ok, opened} =
      Host.act(
        CredentialUI,
        A2uiMessage.ash_action(CredentialUI, "start_edit", %{"recordId" => ctx.credential.id}),
        as(editor)
      )

    form =
      Enum.find_value(opened, fn
        %{"updateDataModel" => %{"path" => "/form", "value" => value}} -> value
        _other -> nil
      end)

    assert form["issuer"] == @issuer

    before = events(ctx)
    submit(ctx.credential, Map.put(form, "issuer", "Example Allied Health Council"), as(editor))

    assert %{issuer: "Example Allied Health Council", expires_on: ~D[2030-01-31]} = stored(ctx)
    assert [event] = events(ctx) -- before
    assert to_string(event.action) == "correct"
  end

  defp submit(credential, values, opts) do
    Host.act(
      CredentialUI,
      A2uiMessage.ash_action(CredentialUI, "submit_form", %{
        "recordId" => credential.id,
        "values" => values
      }),
      opts
    )
  end

  defp stored(ctx),
    do: Ash.get!(Credential, ctx.credential.id, authorize?: false, tenant: ctx.admin.tenant)

  defp events(ctx) do
    EventLog
    |> Ash.Query.filter(record_id == ^ctx.credential.id)
    |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]
end
