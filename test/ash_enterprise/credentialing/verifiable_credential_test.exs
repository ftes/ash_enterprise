defmodule AshEnterprise.Credentialing.VerifiableCredentialTest do
  @moduledoc """
  The credential in the W3C Verifiable Credentials Data Model 2.0 vocabulary
  (`AshEnterprise.Credentialing.VerifiableCredential`), a façade compiled in every
  environment and addressed by its own type token.

  The refusals come first: the secured licence number for a reader without its grant
  (read as hidden; a filter, a sort or a calculation over it refused as forbidden),
  another tenant's credential, a token nobody registered, and a status write the
  vocabulary refuses with its reason. Each one, got wrong, shows a value without raising.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  import Ash.Expr, only: [expr: 1]

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias Ash.Error.Forbidden.ForbiddenField
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Credential, VerifiableCredential}
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.{Registry, Walk}

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @token "verifiable_credential"
  @issuer "Example Nursing and Midwifery Board"

  setup do
    admin = tenant!()
    Map.merge(%{admin: admin}, credential!(admin))
  end

  describe "a reader without the secured column's grant" do
    setup ctx do
      %{reader: member!(ctx.admin, "Reviewer", [{Credential, :read, :global}])}
    end

    test "reads the licence number as hidden, and the rest in the vocabulary's words", ctx do
      assert [row] = Credentialing.list_verifiable_credentials!(as(ctx.reader))

      assert %Ash.ForbiddenField{field: :licence_number} = row.licence_number
      assert row.id == ctx.credential.id
      assert row.type == :licence
      assert row.issuer == @issuer
      assert row.valid_until == ~D[2030-01-31]
      assert row.credential_status == :pending
      assert row.credential_subject_id == ctx.credential.clinician_id
    end

    test "may not filter on the licence number: the filter is refused as forbidden, never answered",
         ctx do
      # `is_nil` is the filter an answer would most mislead on: a withheld value read as
      # nil matches every row, and the row would come back with the placeholder in it.
      for filter <- [
            expr(licence_number == ^ctx.number),
            expr(is_nil(licence_number)),
            expr(issuer == ^@issuer or licence_number == ^ctx.number)
          ] do
        query = Ash.Query.do_filter(VerifiableCredential, filter)

        assert {:error, %Ash.Error.Forbidden{errors: errors}} = Ash.read(query, as(ctx.reader))
        assert [%ForbiddenField{field: :licence_number}] = errors
        assert {:error, %Ash.Error.Forbidden{}} = Ash.read_one(query, as(ctx.reader))
        assert {:error, %Ash.Error.Forbidden{}} = Ash.first(query, :id, as(ctx.reader))

        assert {:error, %Ash.Error.Forbidden{}} =
                 Ash.first(query, :licence_number, as(ctx.reader))
      end

      assert [row] =
               VerifiableCredential
               |> Ash.Query.filter(issuer == ^@issuer)
               |> Ash.read!(as(ctx.reader))

      assert row.id == ctx.credential.id
    end

    test "may not sort by the licence number", ctx do
      assert {:error, %Ash.Error.Forbidden{errors: [%ForbiddenField{field: :licence_number}]}} =
               VerifiableCredential
               |> Ash.Query.sort(:licence_number)
               |> Ash.read(as(ctx.reader))
    end

    test "the holder of the grant filters on the licence number and gets the answer", ctx do
      holder =
        member!(ctx.admin, "Holder", [
          {Credential, :read, :global},
          {@number_key, :read, :global}
        ])

      query =
        VerifiableCredential
        |> Ash.Query.filter(licence_number == ^ctx.number)

      assert [%{id: id, licence_number: number}] = Ash.read!(query, as(holder))
      assert id == ctx.credential.id
      assert number == ctx.number
      assert %{id: ^id} = Ash.read_one!(query, as(holder))
      assert Ash.first!(query, :licence_number, as(holder)) == ctx.number

      assert [] =
               VerifiableCredential
               |> Ash.Query.filter(is_nil(licence_number))
               |> Ash.read!(as(holder))
    end

    test "may not compute a calculation over the licence number; the holder of the grant may",
         ctx do
      for calculation <- [
            expr(string_length(licence_number)),
            expr(issuer <> licence_number),
            expr(if(is_nil(licence_number), do: 0, else: 1))
          ] do
        assert {:error, error} =
                 VerifiableCredential
                 |> Ash.Query.calculate(:probe, :string, calculation)
                 |> Ash.read(as(ctx.reader))

        assert Exception.message(error) =~ ":probe reads :licence_number"
        refute Exception.message(error) =~ ctx.number
      end

      holder =
        member!(ctx.admin, "Holder", [
          {Credential, :read, :global},
          {@number_key, :read, :global}
        ])

      expected = String.length(ctx.number)

      assert [%{calculations: %{probe: ^expected}}] =
               VerifiableCredential
               |> Ash.Query.calculate(:probe, :integer, expr(string_length(licence_number)))
               |> Ash.read!(as(holder))
    end

    test "an aggregate over the licence number is refused", ctx do
      assert {:error, _} = Ash.max(VerifiableCredential, :licence_number, as(ctx.reader))

      assert {:error, _} =
               VerifiableCredential
               |> Ash.Query.filter(licence_number == ^ctx.number)
               |> Ash.count(as(ctx.reader))

      # `Ash.list/3` filters out nil values, which is a filter on the licence number.
      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.list(VerifiableCredential, :licence_number, as(ctx.reader))
    end

    test "gets an unreadable gap explaining it, naming no source row", ctx do
      auditor =
        member!(ctx.admin, "Auditor", [
          {Credential, :read, :global},
          {EventLog, :read, :global},
          {User, :read, :global}
        ])

      {:ok, %{explanation: explanation} = result} =
        explain(auditor, ctx.credential.id, "licence_number")

      assert explanation.steps == []
      assert [%{kind: :unreadable, receipt: nil, summary: nil, at: nil}] = explanation.gaps
      refute inspect(result) =~ "credential/"
      refute inspect(result) =~ ctx.number
    end

    test "the holder of the grant reads the number", ctx do
      holder =
        member!(ctx.admin, "Holder", [
          {Credential, :read, :global},
          {@number_key, :read, :global}
        ])

      assert [%{licence_number: number}] = Credentialing.list_verifiable_credentials!(as(holder))
      assert number == ctx.number
    end

    test "a reader with no grant on credentials gets no row", ctx do
      nobody = member!(ctx.admin, "Nobody", [])
      assert Credentialing.list_verifiable_credentials!(as(nobody)) == []
    end
  end

  describe "another tenant" do
    test "reads none of this tenant's credentials, and cannot explain one", ctx do
      other = tenant!()

      assert Credentialing.list_verifiable_credentials!(as(other)) == []

      assert {:ok, []} =
               Ash.read(VerifiableCredential, actor: ctx.admin.actor, tenant: other.tenant)

      assert {:error, seen} = explain(other, ctx.credential.id, "valid_until")
      assert {:error, unseen} = explain(other, Ash.UUID.generate(), "valid_until")
      assert mask(seen) == mask(unseen)
    end

    test "cannot read or explain this tenant's issuer, and an unknown id refuses the same way",
         ctx do
      other = tenant!()

      assert {:error, _} = Credentialing.get_verifiable_credential(ctx.credential.id, as(other))

      assert {:error, seen} = explain(other, ctx.credential.id, "issuer")
      assert {:error, unseen} = explain(other, Ash.UUID.generate(), "issuer")
      assert mask(seen) == mask(unseen)
      refute inspect(seen) =~ @issuer
    end

    test "a read with no tenant is refused", ctx do
      assert {:error, _} = Ash.read(VerifiableCredential, actor: ctx.admin.actor)
    end
  end

  describe "the type token" do
    test "is the façade's own, and its addresses explain" do
      assert Registry.resource(@token) == {:ok, VerifiableCredential}
      assert Registry.token(VerifiableCredential) == {:ok, @token}
    end

    test "an unknown token names no type", ctx do
      assert {:error, error} =
               Walk.explain(
                 "#{Provenance.base()}/verifiable_credentials/#{ctx.credential.id}#valid_until",
                 as(ctx.admin)
               )

      assert Exception.message(error) =~ "names no known type"
    end
  end

  describe "writes" do
    test "a status is refused by the route with its reason, before the credential is touched",
         ctx do
      before = events_for(ctx.credential, ctx.admin)

      for status <- [:active, :pending] do
        assert {:error, %Ash.Error.Invalid{errors: [error]}} =
                 Credentialing.set_verifiable_credential_status(
                   ctx.credential.id,
                   status,
                   as(ctx.admin)
                 )

        assert %Ash.Error.Changes.InvalidAttribute{field: :credential_status, value: ^status} =
                 error

        assert Exception.message(error) =~
                 ":credential_status cannot be set to #{inspect(status)}"

        assert Exception.message(error) =~ "only through its governed activation"
      end

      assert %{status: :pending} = Ash.get!(Credential, ctx.credential.id, as(ctx.admin))
      assert events_for(ctx.credential, ctx.admin) == before
    end

    test "a correction is the credential's own correct: one audit row, on the credential",
         ctx do
      before = events_for(ctx.credential, ctx.admin)

      corrected =
        Credentialing.correct_verifiable_credential!(
          ctx.credential.id,
          %{valid_until: ~D[2031-06-30]},
          as(ctx.admin)
        )

      assert corrected.valid_until == ~D[2031-06-30]
      assert corrected.issuer == @issuer

      assert %{expires_on: ~D[2031-06-30], issuer: @issuer} =
               Ash.get!(Credential, ctx.credential.id, as(ctx.admin))

      assert [event] = events_for(ctx.credential, ctx.admin) -- before
      assert to_string(event.action) == "correct"
      assert to_string(event.resource) =~ "Credentialing.Credential"
    end

    test "a reader the credential's policy does not let write changes nothing", ctx do
      reader = member!(ctx.admin, "Reviewer", [{Credential, :read, :global}])

      assert {:error, _} =
               Credentialing.correct_verifiable_credential(
                 ctx.credential.id,
                 %{valid_until: ~D[2031-06-30], issuer: "Someone else"},
                 as(reader)
               )

      assert %{expires_on: ~D[2030-01-31], issuer: @issuer} =
               Ash.get!(Credential, ctx.credential.id, as(ctx.admin))
    end

    test "an issuer correction is the credential's own correct, and keeps the expiry date",
         ctx do
      before = events_for(ctx.credential, ctx.admin)

      corrected =
        Credentialing.correct_verifiable_credential!(
          ctx.credential.id,
          %{issuer: "Example Allied Health Council"},
          as(ctx.admin)
        )

      assert corrected.issuer == "Example Allied Health Council"
      assert corrected.valid_until == ~D[2030-01-31]

      assert %{issuer: "Example Allied Health Council", expires_on: ~D[2030-01-31]} =
               Ash.get!(Credential, ctx.credential.id, as(ctx.admin))

      assert [event] = events_for(ctx.credential, ctx.admin) -- before
      assert to_string(event.action) == "correct"
      assert to_string(event.resource) =~ "Credentialing.Credential"
    end

    test "an issuer longer than the credential takes is refused, and nothing is written", ctx do
      before = events_for(ctx.credential, ctx.admin)

      assert {:error, %Ash.Error.Invalid{}} =
               Credentialing.correct_verifiable_credential(
                 ctx.credential.id,
                 %{issuer: String.duplicate("x", 201)},
                 as(ctx.admin)
               )

      assert %{issuer: @issuer} = Ash.get!(Credential, ctx.credential.id, as(ctx.admin))
      assert events_for(ctx.credential, ctx.admin) == before
    end

    test "another tenant's issuer correction finds no credential, and changes nothing", ctx do
      other = tenant!()

      assert {:error, _} =
               Credentialing.correct_verifiable_credential(
                 ctx.credential.id,
                 %{issuer: "Someone else"},
                 as(other)
               )

      assert %{issuer: @issuer} = Ash.get!(Credential, ctx.credential.id, as(ctx.admin))
    end
  end

  describe "explain" do
    test "valid_until is derived from expires_on, and on to the correction that set it", ctx do
      Credentialing.correct_verifiable_credential!(
        ctx.credential.id,
        %{valid_until: ~D[2031-06-30]},
        as(ctx.admin)
      )

      auditor =
        member!(ctx.admin, "Auditor", [
          {Credential, :read, :global},
          {EventLog, :read, :global},
          {User, :read, :global}
        ])

      {:ok, %{explanation: explanation}} = explain(auditor, ctx.credential.id, "valid_until")

      derived = Enum.find(explanation.steps, &(&1.relation == :was_derived_from))
      base = Provenance.base()
      assert iri(derived.entity) == "#{base}/#{@token}/#{ctx.credential.id}#valid_until"
      assert iri(derived.antecedent) == "#{base}/credential/#{ctx.credential.id}#expires_on"
      assert derived.plan.key == @token

      assert derived.plan.version ==
               AshStrangler.Facade.Info.mapping_version(VerifiableCredential)

      generated = Enum.find(explanation.steps, &(&1.relation == :was_generated_by))
      assert iri(generated.entity) == "#{base}/credential/#{ctx.credential.id}#expires_on"
      assert generated.summary =~ "correct"
      assert explanation.gaps == []
    end
  end

  describe "the issuer" do
    setup ctx do
      auditor =
        member!(ctx.admin, "Auditor", [
          {Credential, :read, :global},
          {EventLog, :read, :global},
          {User, :read, :global}
        ])

      %{auditor: auditor}
    end

    test "is derived from the credential's issuer, and on to the record that set it", ctx do
      {:ok, %{explanation: explanation}} = explain(ctx.auditor, ctx.credential.id, "issuer")

      base = Provenance.base()
      source = "#{base}/credential/#{ctx.credential.id}#issuer"

      derived = Enum.find(explanation.steps, &(&1.relation == :was_derived_from))
      assert iri(derived.entity) == "#{base}/#{@token}/#{ctx.credential.id}#issuer"
      assert iri(derived.antecedent) == source
      assert derived.value == {:value, @issuer}
      assert derived.plan.key == @token

      generated = Enum.find(explanation.steps, &(&1.relation == :was_generated_by))
      assert iri(generated.entity) == source
      assert generated.value == {:value, @issuer}
      assert generated.summary =~ "record"
      assert "audit_event:" <> _ = generated.activity

      assert Enum.any?(
               explanation.steps,
               &(&1.relation == :was_associated_with and &1.activity == generated.activity)
             )

      assert explanation.gaps == []
    end

    test "after a correction through the vocabulary, traces to that correction", ctx do
      before = events_for(ctx.credential, ctx.admin)

      Credentialing.correct_verifiable_credential!(
        ctx.credential.id,
        %{issuer: "Example Allied Health Council"},
        as(ctx.admin)
      )

      [event] = events_for(ctx.credential, ctx.admin) -- before

      {:ok, %{explanation: explanation}} = explain(ctx.auditor, ctx.credential.id, "issuer")

      generated = Enum.find(explanation.steps, &(&1.relation == :was_generated_by))

      assert iri(generated.entity) ==
               "#{Provenance.base()}/credential/#{ctx.credential.id}#issuer"

      assert generated.activity == "audit_event:#{event.id}"
      assert generated.summary =~ "correct"
      assert generated.value == {:value, "Example Allied Health Council"}
      assert explanation.gaps == []
    end

    test "a credential recorded without one reads nil, and explains as one never-set gap",
         ctx do
      credential =
        Credentialing.record_credential!(
          %{
            kind: :certification,
            number: "SYN-#{System.unique_integer([:positive])}",
            expires_on: ~D[2030-01-31],
            clinician_id: ctx.clinician.id
          },
          as(ctx.admin)
        )

      assert %{issuer: nil} =
               Credentialing.get_verifiable_credential!(credential.id, as(ctx.admin))

      assert {:ok, %{explanation: explanation}} = explain(ctx.auditor, credential.id, "issuer")

      refute Enum.any?(explanation.steps, &(&1.relation == :was_generated_by))
      source = "#{Provenance.base()}/credential/#{credential.id}#issuer"

      # One gap: no value was ever recorded. Not a purged history, and no
      # second gap for a modification that never happened.
      assert [gap] = explanation.gaps
      assert gap.kind == :not_recorded
      assert iri(gap.of) == source
      assert gap.summary == "No value has been recorded for this attribute."
    end
  end

  describe "the profile" do
    test "sets every opt-out, adds no system column, and declares no rule of its own" do
      assert Ash.DataLayer.data_layer(VerifiableCredential) == Ash.DataLayer.Simple
      assert Ash.Resource.Info.authorizers(VerifiableCredential) == []
      assert Ash.Resource.Info.multitenancy_strategy(VerifiableCredential) == nil
      refute AshEvents.Events in Spark.extensions(VerifiableCredential)

      names = VerifiableCredential |> Ash.Resource.Info.attributes() |> Enum.map(& &1.name)

      assert Enum.sort(names) ==
               Enum.sort([
                 :id,
                 :type,
                 :issuer,
                 :credential_subject_id,
                 :valid_until,
                 :credential_status,
                 :licence_number
               ])

      assert Ash.Resource.Info.attribute(VerifiableCredential, :licence_number).sensitive?
    end
  end

  defp credential!(admin) do
    clinic = Credentialing.register_clinic!("VC #{System.unique_integer([:positive])}", as(admin))

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        as(admin)
      )

    number = "SYN-#{System.unique_integer([:positive])}"

    credential =
      Credentialing.record_credential!(
        %{
          kind: :licence,
          number: number,
          issuer: @issuer,
          expires_on: ~D[2030-01-31],
          clinician_id: clinician.id
        },
        as(admin)
      )

    %{credential: credential, number: number, clinician: clinician}
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]

  defp explain(member, id, attribute),
    do: Walk.explain("#{Provenance.base()}/#{@token}/#{id}##{attribute}", as(member))

  defp events_for(record, member) do
    EventLog
    |> Ash.Query.filter(record_id == ^record.id)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!(authorize?: false, tenant: member.tenant)
  end

  defp iri(address), do: AshProvenance.Address.to_iri(address)

  # Only the id differs between the two addresses, so the two refusals may not differ in anything else.
  defp mask(error), do: error |> Exception.message() |> String.replace(~r/[0-9a-f-]{36}/, "<id>")
end
