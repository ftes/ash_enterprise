defmodule AshEnterprise.Provenance.IntegrityTest do
  @moduledoc """
  Integrity anchors on an audit step (ADR 0078, section 7): the recorded
  audit-chain verification decides a step's status — nil when none is
  recorded or the event postdates the verification, `:verified` when the
  verification covered the event and found nothing, `:altered` when it
  found the row changed behind the chain's back. Where a break is and how
  many rows fail stay with the compliance finding: the answer carries a
  status only, and the verifier's vocabulary — which places a break between
  the `:verified` rows before it and the `:broken_link` rows after — only to a
  reader who may read the finding. Every other reader gets the same answer for
  every row of a chain with a finding: no status, and a summary saying the
  chain could not be verified.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshCompliance.Resources.Finding
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.ChainVerifyWorker
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Provenance
  alias AshEnterprise.Repo

  setup do
    admin = tenant!()
    unique = System.unique_integer([:positive])

    reader =
      member!(admin, "Integrity reader #{unique}", [
        {Task, :read, :basic},
        {EventLog, :read, :global},
        {User, :read, :global}
      ])

    # Action items are owner-only: the reader explains their own.
    %{admin: admin, reader: reader, task: Task.capture!("Anchor #{unique}", as(reader))}
  end

  test "no recorded verification means not checked", %{reader: reader, task: task} do
    {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

    assert is_nil(step(explanation, :was_generated_by).integrity)
  end

  test "a verification the event predates reads verified, and a later event is not checked", %{
    reader: reader,
    task: task
  } do
    assert {:ok, _} = ChainVerifyWorker.run()

    {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

    integrity = step(explanation, :was_generated_by).integrity
    assert integrity.anchor == :audit_chain
    assert integrity.status == :verified

    # The status and its verified_at are all the answer learns: no counts, no
    # finding positions, no ids from the evidence artifact.
    refute inspect(explanation) =~ "findings"

    # A write after the verification was never checked: nil, never :verified.
    later = Task.capture!("After the check", as(reader))

    {:ok, %{explanation: later_explanation}} = explain(reader, "task", later.id, "title")

    assert is_nil(step(later_explanation, :was_generated_by).integrity)
  end

  describe "a chain with a finding" do
    # Three credentials, readable to anyone holding the credential grant: one
    # written before the altered row, the altered row, and one after it. The
    # verification finds the altered row. Two readers with the same reach,
    # one of whom may also read the compliance finding.
    setup %{admin: admin} do
      unique = System.unique_integer([:positive])
      reach = [{Credential, :read, :global}, {EventLog, :read, :global}, {User, :read, :global}]

      auditor = member!(admin, "Chain auditor #{unique}", reach ++ [{Finding, :read, :global}])
      reader = member!(admin, "Chain reader #{unique}", reach)

      clinic = Credentialing.register_clinic!("Chain #{unique}", as(admin))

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

      [before, altered, later] =
        for _ <- 1..3 do
          Credentialing.record_credential!(
            %{
              kind: :certification,
              number: "SYN-#{System.unique_integer([:positive])}",
              expires_on: ~D[2030-01-31],
              clinician_id: clinician.id
            },
            as(admin)
          )
        end

      quietly_change_record!(admin.tenant, altered.id)
      org = admin.tenant

      assert {:ok, outcomes} = ChainVerifyWorker.run()
      assert {^org, findings} = List.keyfind(outcomes, org, 0)
      assert findings > 0

      %{
        auditor: auditor,
        chain_reader: reader,
        clinician: clinician,
        before: before,
        altered: altered,
        later: later
      }
    end

    test "a reader who may read the finding gets the verifier's vocabulary", ctx do
      assert status(ctx.auditor, ctx.before) == :verified
      assert status(ctx.auditor, ctx.altered) == :altered
      assert status(ctx.auditor, ctx.later) == :broken_link

      refute generated(ctx.auditor, ctx.later).summary =~ "could not be verified"
    end

    test "any other reader cannot place the break: every row reads alike", ctx do
      shapes =
        for credential <- [ctx.before, ctx.altered, ctx.later] do
          generated = generated(ctx.chain_reader, credential)

          # No status at all, and the summary says why, without a position.
          assert is_nil(generated.integrity)
          assert generated.summary =~ "; the audit chain could not be verified"
          {generated.integrity, generated.summary, generated.granularity}
        end

      # The three rows read the same, so nothing tells one from another.
      assert [_one] = Enum.uniq(shapes)
      refute inspect(shapes) =~ "broken_link"
      refute inspect(shapes) =~ "altered"
    end

    test "a row written after the verification is not checked, for either reader", ctx do
      unchecked =
        Credentialing.record_credential!(
          %{
            kind: :certification,
            number: "SYN-#{System.unique_integer([:positive])}",
            expires_on: ~D[2030-01-31],
            clinician_id: ctx.clinician.id
          },
          as(ctx.admin)
        )

      for who <- [ctx.auditor, ctx.chain_reader] do
        generated = generated(who, unchecked)
        assert is_nil(generated.integrity)
        refute generated.summary =~ "could not be verified"
      end
    end
  end

  # -- Helpers -------------------------------------------------------------

  defp as(ctx), do: [actor: ctx.actor, tenant: ctx.tenant]

  defp explain(ctx, type, id, attribute) do
    Provenance.explain("#{Provenance.base()}/#{type}/#{id}##{attribute}",
      actor: ctx.actor,
      tenant: ctx.tenant
    )
  end

  defp step(explanation, relation), do: Enum.find(explanation.steps, &(&1.relation == relation))

  defp generated(who, credential) do
    {:ok, %{explanation: explanation}} = explain(who, "credential", credential.id, "expires_on")
    step(explanation, :was_generated_by)
  end

  defp status(who, credential), do: generated(who, credential).integrity.status

  # Changes one record's event behind the immutability trigger's back, which
  # the chain's hash catches — `retention_test.exs`'s
  # `quietly_change_first!/2`, pointed at the event this test explains. A
  # jsonb column carries the change, not `action`, whose atom type would
  # refuse to load the tampered row at all.
  defp quietly_change_record!(org, record_id) do
    Repo.query!("ALTER TABLE audit_events DISABLE TRIGGER audit_events_immutable")

    try do
      Repo.query!(
        "UPDATE audit_events SET changed_attributes = changed_attributes || '{\"quietly_changed\": true}'::jsonb " <>
          "WHERE organization_id = $1::uuid AND record_id = $2::uuid",
        [Ecto.UUID.dump!(org), Ecto.UUID.dump!(record_id)]
      )
    after
      Repo.query!("ALTER TABLE audit_events ENABLE TRIGGER audit_events_immutable")
    end
  end
end
