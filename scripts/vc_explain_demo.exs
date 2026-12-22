# The Elixir half of scripts/vc-explain-demo.sh: a credential read in the W3C Verifiable
# Credentials 2.0 vocabulary (`AshEnterprise.Credentialing.VerifiableCredential`), its
# `valid_until` corrected through the vocabulary and explained down to that write, its
# `issuer` explained down to the write that recorded it, and its secured licence number
# unreadable to a person without the column's grant. Run by the shell
# script (`mix run`), never on its own: it reads the instance's database from DB_NAME, PGHOST
# and PGPORT.
#
# Every check raises with what it expected and what it saw, so a broken step stops the run.

defmodule VcExplainDemo do
  @moduledoc false

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Credentialing.DemoData, as: ClinicData
  alias AshEnterprise.Platform.DemoTenant
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.DemoData

  @token "verifiable_credential"
  @number "DEMO-RN-0002"
  @issuer "Example Nursing and Midwifery Board"
  @corrected ~D[2031-06-30]

  def run do
    organization = DemoTenant.find() || raise "the demo tenant is not provisioned"
    tenant = organization.id

    coordinator_email = ClinicData.coordinator_email()
    # The first committee member: reads every credential, holds no grant on the licence number.
    member_email = ClinicData.emails() |> Enum.at(1)
    coordinator = DemoData.actor!(coordinator_email, tenant)
    member = DemoData.actor!(member_email, tenant)
    # The coordinator's role reads the clinic's records, not the audit log: the tenant's
    # administrator, who reads both, asks why.
    admin = DemoData.actor!(DemoTenant.admin_email(), tenant)

    credential =
      Credential
      |> Ash.Query.filter(number == ^@number)
      |> Ash.read_one!(authorize?: false, tenant: tenant)

    expect!(credential != nil, "the seeded credential #{@number}", "a row", nil)

    read_in_the_vocabulary!(coordinator, tenant, credential)
    activation_approval!(tenant)
    event = correct!(coordinator, tenant, credential)
    explain_valid_until!(admin, coordinator_email, tenant, credential, event)
    explain_issuer!(admin, coordinator_email, tenant, credential)
    status_refused!(coordinator, tenant, credential)
    unreadable_without_the_grant!(member, tenant, credential)
  end

  # The coordinator, who holds the licence number's grant, reads the credential in the
  # vocabulary's words.
  defp read_in_the_vocabulary!(coordinator, tenant, credential) do
    vc =
      Credentialing.get_verifiable_credential!(credential.id, actor: coordinator, tenant: tenant)

    expect!(
      vc.valid_until == credential.expires_on,
      "valid_until is expires_on",
      credential.expires_on,
      vc.valid_until
    )

    expect!(
      vc.licence_number == @number,
      "the holder reads the licence number",
      @number,
      vc.licence_number
    )

    expect!(
      vc.credential_subject_id == credential.clinician_id,
      "credential_subject_id",
      credential.clinician_id,
      vc.credential_subject_id
    )

    pass(
      "read: #{@number} as a verifiable_credential: type #{vc.type}, valid_until #{vc.valid_until}, status #{vc.credential_status}"
    )

    expect!(
      vc.issuer == credential.issuer and vc.issuer == @issuer,
      "issuer is the credential's issuer",
      @issuer,
      vc.issuer
    )

    pass("read issuer: #{@number} was issued by #{vc.issuer} (the credential's issuer)")
  end

  # The seed asks for activations but approves none: one waits, one was rejected.
  defp activation_approval!(tenant) do
    activated =
      Credential
      |> Ash.Query.filter(status == :active)
      |> Ash.count!(authorize?: false, tenant: tenant)

    expect!(activated == 0, "the seed approves no activation", 0, activated)

    pass(
      "activation: the seed has no approved activation, so valid_until's chain ends at its correction"
    )
  end

  # The coordinator corrects valid_until through the vocabulary: the credential's own
  # `correct`, one audit row, on the credential.
  defp correct!(coordinator, tenant, credential) do
    before = events(tenant, credential)

    vc =
      Credentialing.correct_verifiable_credential!(
        credential.id,
        %{valid_until: @corrected},
        actor: coordinator,
        tenant: tenant
      )

    expect!(vc.valid_until == @corrected, "the corrected valid_until", @corrected, vc.valid_until)
    expect!(vc.issuer == @issuer, "a valid_until correction keeps the issuer", @issuer, vc.issuer)

    new = events(tenant, credential) -- before
    expect!(length(new) == 1, "one audit row for the correction", 1, length(new))
    [event] = new

    expect!(
      to_string(event.action) == "correct",
      "the audit row's action",
      "correct",
      event.action
    )

    expect!(
      to_string(event.resource) == to_string(Credential),
      "the audit row is the credential's",
      Credential,
      event.resource
    )

    pass(
      "correct: valid_until #{credential.expires_on} -> #{@corrected}; audit row #{event.id} (correct, on the credential)"
    )

    event
  end

  # Why on valid_until, asked by the administrator: derived from the credential's expires_on
  # through the vocabulary's mapping, and expires_on generated by the correction, made by the
  # coordinator.
  defp explain_valid_until!(admin, coordinator_email, tenant, credential, event) do
    {:ok, %{explanation: explanation, correlation_ids: correlation_ids}} =
      explain(admin, tenant, credential.id, "valid_until")

    derived = step!(explanation, :was_derived_from)
    source = "#{Provenance.base()}/credential/#{credential.id}#expires_on"

    expect!(
      iri(derived.antecedent) == source,
      "valid_until's antecedent",
      source,
      iri(derived.antecedent)
    )

    expect!(derived.plan.key == @token, "the mapping's plan", @token, derived.plan.key)

    generated =
      Enum.find(
        explanation.steps,
        &(&1.relation == :was_generated_by and iri(&1.entity) == source)
      )

    expect!(
      generated != nil,
      "expires_on's write",
      "a was_generated_by step",
      inspect(explanation.steps)
    )

    activity = "audit_event:#{event.id}"

    expect!(
      generated.activity == activity,
      "the write is the correction's audit row",
      activity,
      generated.activity
    )

    expect!(generated.summary =~ "correct", "the write's summary", "correct", generated.summary)

    associated =
      Enum.find(
        explanation.steps,
        &(&1.relation == :was_associated_with and &1.activity == activity)
      )

    expect!(
      associated && associated.agent_label == coordinator_email,
      "the person who corrected it",
      coordinator_email,
      associated
    )

    expect!(
      is_binary(Map.get(correlation_ids, activity)),
      "the correction carries a correlation id",
      "a binary",
      correlation_ids
    )

    expect!(explanation.gaps == [], "no gap", [], explanation.gaps)

    pass(
      "explain valid_until: from credential#expires_on (#{@token} mapping), set by #{generated.summary} (#{activity}), by #{coordinator_email}"
    )
  end

  # Why on issuer, asked by the administrator: derived from the credential's issuer through the
  # vocabulary's mapping, and the issuer generated by the coordinator's `record`. The
  # valid_until correction above sent only valid_until, so it is not the issuer's write.
  defp explain_issuer!(admin, coordinator_email, tenant, credential) do
    {:ok, %{explanation: explanation, correlation_ids: correlation_ids}} =
      explain(admin, tenant, credential.id, "issuer")

    derived = step!(explanation, :was_derived_from)
    source = "#{Provenance.base()}/credential/#{credential.id}#issuer"

    expect!(
      iri(derived.antecedent) == source,
      "issuer's antecedent",
      source,
      iri(derived.antecedent)
    )

    expect!(derived.plan.key == @token, "the mapping's plan", @token, derived.plan.key)

    generated =
      Enum.find(
        explanation.steps,
        &(&1.relation == :was_generated_by and iri(&1.entity) == source)
      )

    expect!(
      generated != nil,
      "the issuer's write",
      "a was_generated_by step",
      inspect(explanation.steps)
    )

    expect!(
      generated.value == {:value, @issuer},
      "the write set the issuer",
      @issuer,
      generated.value
    )

    expect!(
      generated.summary =~ "record",
      "the issuer was set when the credential was recorded",
      "record",
      generated.summary
    )

    associated =
      Enum.find(
        explanation.steps,
        &(&1.relation == :was_associated_with and &1.activity == generated.activity)
      )

    expect!(
      associated && associated.agent_label == coordinator_email,
      "the person who recorded it",
      coordinator_email,
      associated
    )

    expect!(
      is_binary(Map.get(correlation_ids, generated.activity)),
      "the record carries a correlation id",
      "a binary",
      correlation_ids
    )

    expect!(explanation.gaps == [], "no gap", [], explanation.gaps)

    pass(
      "explain issuer: from credential#issuer (#{@token} mapping), set by #{generated.summary} (#{generated.activity}), by #{coordinator_email}"
    )
  end

  # A status is refused through the vocabulary, with its reason, and nothing is written.
  defp status_refused!(coordinator, tenant, credential) do
    before = events(tenant, credential)

    {:error, %Ash.Error.Invalid{} = error} =
      Credentialing.set_verifiable_credential_status(credential.id, :active,
        actor: coordinator,
        tenant: tenant
      )

    message = Exception.message(error)

    expect!(
      message =~ ":credential_status cannot be set to :active",
      "the refusal names the value",
      ":active",
      message
    )

    expect!(
      message =~ "governed activation",
      "the refusal gives the reason",
      "governed activation",
      message
    )

    expect!(
      events(tenant, credential) == before,
      "a refusal writes nothing",
      before,
      events(tenant, credential)
    )

    pass("status: credential_status :active refused with its reason; nothing written")
  end

  # A committee member reads credentials but holds no grant on the licence number: the value is
  # hidden in the vocabulary, a filter on it matches nothing, and explaining it is an unreadable
  # gap that names no source row.
  defp unreadable_without_the_grant!(member, tenant, credential) do
    vc = Credentialing.get_verifiable_credential!(credential.id, actor: member, tenant: tenant)

    expect!(
      match?(%Ash.ForbiddenField{}, vc.licence_number),
      "the licence number is hidden",
      "%Ash.ForbiddenField{}",
      vc.licence_number
    )

    found =
      AshEnterprise.Credentialing.VerifiableCredential
      |> Ash.Query.filter(licence_number == ^@number)
      |> Ash.read!(actor: member, tenant: tenant)

    expect!(found == [], "a filter on the hidden value matches nothing", [], found)

    {:ok, %{explanation: explanation} = answer} =
      explain(member, tenant, credential.id, "licence_number")

    kinds = Enum.map(explanation.gaps, & &1.kind)
    expect!(kinds == [:unreadable], "explaining it is an unreadable gap", [:unreadable], kinds)
    expect!(explanation.steps == [], "no step is named", [], explanation.steps)
    refute!(inspect(answer) =~ @number, "the licence number appears in the answer")
    refute!(inspect(answer) =~ "/credential/", "the answer names the source row")

    pass(
      "unreadable: without the number's grant, licence_number reads hidden, filters match nothing, and explain is an unreadable gap"
    )
  end

  # --- helpers ---------------------------------------------------------------------------------

  defp explain(actor, tenant, id, attribute),
    do:
      Provenance.explain("#{Provenance.base()}/#{@token}/#{id}##{attribute}",
        actor: actor,
        tenant: tenant
      )

  defp events(tenant, record) do
    EventLog
    |> Ash.Query.filter(record_id == ^record.id)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!(authorize?: false, tenant: tenant)
  end

  defp step!(explanation, relation) do
    case Enum.filter(explanation.steps, &(&1.relation == relation)) do
      [step] -> step
      steps -> raise "expected one #{relation} step, got #{length(steps)}: #{inspect(steps)}"
    end
  end

  defp iri(address), do: AshProvenance.Address.to_iri(address)

  defp expect!(true, _what, _expected, _got), do: :ok

  defp expect!(false, what, expected, got),
    do: raise("#{what}: expected #{inspect(expected)}, got #{inspect(got)}")

  defp expect!(nil, what, expected, got), do: expect!(false, what, expected, got)

  defp refute!(false, _message), do: :ok
  defp refute!(true, message), do: raise(message)

  defp pass(message), do: IO.puts("PASS  #{message}")
end

VcExplainDemo.run()
