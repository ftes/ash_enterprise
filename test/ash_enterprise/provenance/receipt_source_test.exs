defmodule AshEnterprise.Provenance.ReceiptSourceTest do
  @moduledoc """
  The receipt of a value (`AshEnterprise.Provenance.ReceiptSource`, ADR 0078's
  2026-12-12 amendment). What must not happen comes first: an address that opens
  something for a reader who may not have it, two refusals a reader could tell apart, a
  value the reader may not see, a failure drawn as an answer. Then what each kind of
  answer says.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3, actor: 1]

  alias AshEnterprise.Accounts.{Team, User}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Flags
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.{ReceiptSource, Registry}
  alias AshProvenance.{Address, Explanation, Gap, Integrity, Step}

  @number "SYNTHETIC-NUMBER-4471"
  @reach [{EventLog, :read, :global}, {User, :read, :global}]

  setup do
    admin = tenant!()
    Flags.set_flag!("ont_why", %{state: :on}, actor: admin.actor, tenant: admin.tenant)
    reader = member!(admin, "Reader", [{Credential, :read, :global} | @reach])

    %{admin: admin, reader: reader, credential: credential!(admin)}
  end

  defp as(person), do: [actor: person.actor, tenant: person.tenant]

  # The flags are resolved into a person's context once per request.
  defp fresh(person), do: %{person | actor: actor(person.user)}

  defp credential!(admin) do
    clinic = Credentialing.register_clinic!("Clinic", as(admin))

    clinician =
      Credentialing.register_clinician!(
        %{
          first_name: "Synthetic",
          last_name: "Person",
          job_title: "Nurse",
          clinic_id: clinic.id
        },
        as(admin)
      )

    Credentialing.record_credential!(
      %{
        kind: :licence,
        number: @number,
        expires_on: ~D[2030-01-31],
        clinician_id: clinician.id
      },
      as(admin)
    )
  end

  defp address(type, id, field), do: "#{Provenance.base()}/#{type}/#{id}##{field}"
  defp ask(address, person), do: ReceiptSource.explain(address, as(fresh(person)))

  # A refusal says what was asked; everything else in it is compared.
  defp refusal({:error, receipt}), do: Map.delete(receipt, :address)

  describe "what an address must not open" do
    test "every refusal is the same, whatever the reason", %{
      admin: admin,
      reader: reader,
      credential: credential
    } do
      elsewhere = tenant!()
      theirs = credential!(elsewhere)
      ungranted = member!(admin, "No credential grant", @reach)

      refusals = [
        # Not there at all.
        ask(address("credential", Ash.UUID.generate(), "expires_on"), reader),
        # In another tenant.
        ask(address("credential", theirs.id, "expires_on"), reader),
        # There, and not this person's to read.
        ask(address("credential", credential.id, "expires_on"), ungranted),
        # A type nobody declared, and one left out on purpose.
        ask(address("nothing_like_it", credential.id, "expires_on"), reader),
        ask(address("finding", Ash.UUID.generate(), "status"), reader),
        ask(address("user", reader.user.id, "email"), reader),
        # No such field, a field that is not public, and no value address at all.
        ask(address("credential", credential.id, "no_such_field"), reader),
        ask(address("credential", credential.id, "registry_call_id"), reader),
        ask(address("credential", "not-a-uuid", "expires_on"), reader),
        ask("https://elsewhere.example.test/id/credential/#{credential.id}#expires_on", reader),
        ask("not an address", reader),
        ask("", reader)
      ]

      assert [one] = refusals |> Enum.map(&refusal/1) |> Enum.uniq()
      assert [%{mark: :unknown, gap: %{kind: :unreadable}}] = one.steps
    end

    test "the Why page's own door is asked here too", %{
      admin: admin,
      reader: reader,
      credential: credential
    } do
      address = address("credential", credential.id, "expires_on")
      assert {:ok, _receipt} = ask(address, reader)

      "ont_why" |> Flags.get_flag!(as(admin)) |> Flags.turn_off_flag!(as(admin))

      assert refusal(ask(address, reader)) == refusal(ask("not an address", reader))
    end

    test "nobody, and nobody's tenant, opens nothing", %{reader: reader, credential: credential} do
      address = address("credential", credential.id, "expires_on")
      nothing = refusal(ask("not an address", reader))

      assert refusal(ReceiptSource.explain(address, actor: nil, tenant: nil)) == nothing

      assert refusal(ReceiptSource.explain(address, actor: fresh(reader).actor, tenant: nil)) ==
               nothing
    end

    test "a secured value is nowhere in the receipt, and no step passes one off as empty", %{
      admin: admin,
      reader: reader,
      credential: credential
    } do
      withheld = ask(address("credential", credential.id, "number"), reader)
      assert {:ok, receipt} = withheld

      assert receipt.steps != []
      assert Enum.all?(receipt.steps, &(&1[:value] in [nil, :masked]))
      refute dump(withheld) =~ @number

      # Nor for someone who may read the column: it is sensitive, so no step carries it.
      granted =
        member!(admin, "Number reader", [
          {Credential, :read, :global},
          {"AshEnterprise.Credentialing.Credential#number", :read, :global} | @reach
        ])

      refute dump(ask(address("credential", credential.id, "number"), granted)) =~ @number
      # Through the facade over the same column too.
      refute dump(ask(address("verifiable_credential", credential.id, "licence_number"), reader)) =~
               @number
    end
  end

  describe "what a receipt says" do
    test "a value a person set names the write and is admitted", %{admin: admin} do
      writer = member!(admin, "Writer", [{Task, :read, :basic} | @reach])
      task = Task.capture!("SYNTHETIC title", as(writer))

      assert {:ok, receipt} = ask(address("task", task.id, "title"), writer)
      assert receipt.subject_label == "Title"
      refute receipt.cut?

      assert %{mark: :admitted, value: {:value, "SYNTHETIC title"}, at: %DateTime{}} =
               Enum.find(receipt.steps, &(&1.what == "set by"))

      assert Enum.any?(receipt.steps, &(&1[:by] == writer.email))
    end

    test "a newly addressable record answers", %{admin: admin} do
      reader = member!(admin, "Team reader", [{Team, :read, :global} | @reach])
      team = Team |> Ash.read!(tenant: admin.tenant, authorize?: false) |> List.first()

      assert {:ok, receipt} = ask(address("team", team.id, "name"), reader)
      assert receipt.steps != []
    end

    test "each gap says what it is, and none is admitted" do
      for {kind, words} <- [
            unreadable: "not yours to read",
            erased: "erased",
            archived: "past the archive",
            not_recorded: "not recorded",
            failed: "could not be read"
          ] do
        {state, receipt} = build(gaps: [Gap.new!(kind: kind, of: subject())])

        assert [%{mark: :unknown, what: ^words, gap: %{kind: ^kind}}] = receipt.steps
        assert state == if(kind == :failed, do: :error, else: :ok)
      end
    end

    test "a failure beside steps that were read still leaves the answer incomplete" do
      assert {:error, receipt} =
               build(steps: [step()], gaps: [Gap.new!(kind: :failed, of: subject())])

      assert [%{mark: :admitted}, %{mark: :unknown, gap: %{kind: :failed}}] = receipt.steps
    end

    test "a write the audit chain contradicts is in doubt, not admitted" do
      for status <- [:altered, :broken_link] do
        integrity =
          Integrity.new!(anchor: :audit_chain, status: status, verified_at: DateTime.utc_now())

        assert {:ok, %{steps: [%{mark: :unknown}]}} = build(steps: [step(integrity: integrity)])
      end

      doubtful = step(summary: "update rename; the audit chain could not be verified")
      assert {:ok, %{steps: [%{mark: :unknown}]}} = build(steps: [doubtful])
    end

    test "a hidden value is masked, and a step without one gives none" do
      assert {:ok, %{steps: [%{value: :masked}, %{value: nil}]}} =
               build(steps: [step(value: :masked), step(value: nil)])
    end

    test "an answer cut short says so, with the walk's own bounds" do
      assert {:ok, receipt} = build(steps: [step()], cut?: true)
      assert receipt.cut?
      assert receipt.bounds == %{max_depth: 4, max_steps: 100, depth: 1, step_count: 1}
      assert length(receipt.steps) == 1
    end
  end

  test "every registered type is refused alike for an id that names nothing", %{admin: admin} do
    nothing = refusal(ask("not an address", admin))

    for resource <- Registry.resources() do
      {:ok, type} = Registry.token(resource)
      field = resource |> Ash.Resource.Info.public_attributes() |> List.first()

      assert refusal(ask(address(type, Ash.UUID.generate(), field.name), admin)) == nothing, type
    end
  end

  defp dump(term), do: inspect(term, limit: :infinity, printable_limit: :infinity)

  defp subject,
    do:
      Address.new!(
        base: Provenance.base(),
        type: "task",
        id: "0190a0b0-0000-7000-8000-000000000001",
        attribute: "title"
      )

  defp step(opts \\ []) do
    Step.new!(
      [
        relation: :was_generated_by,
        entity: subject(),
        granularity: :value,
        activity: "audit_event:1"
      ] ++
        opts
    )
  end

  defp build(opts) do
    steps = opts[:steps] || []

    explanation =
      Explanation.new!(
        subject: subject(),
        steps: steps,
        gaps: opts[:gaps] || [],
        bounds: %{
          max_depth: 4,
          max_steps: 100,
          depth: 1,
          step_count: length(steps),
          cut?: opts[:cut?] || false
        }
      )

    ReceiptSource.receipt(Address.to_iri(subject()), explanation, %{})
  end
end
