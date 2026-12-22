defmodule AshEnterprise.Audit.KnownAtTest do
  @moduledoc """
  A backtest may see only what had been recorded by its cutoff
  (`AshEnterprise.Audit.KnownAt`).

  Each trap is something that reads as known early if the wrong clock is asked: an event
  dated before the cutoff but recorded after it, a correction, a later cancellation. The
  rest is about the gaps: what the log cannot prove comes back as unknown with its reason,
  never as the value the row holds today.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Accounts.{Team, TeamMembership, User}
  alias AshEnterprise.Audit.{EventLog, KnownAt, Retention}
  alias AshEnterprise.Bpmn.{Definition, Instance}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Repo

  setup do
    admin = tenant!()
    %{admin: admin, org: admin.tenant}
  end

  describe "a later event is not known yet" do
    test "a correction: the snapshot keeps what was believed at the cutoff", ctx do
      team = team!(ctx)
      cutoff = cutoff!(ctx.org)
      update!(team, :update, %{name: "Front desk"}, ctx.org)

      assert snapshot!(Team, team.id, cutoff).fields.name == {:submitted, "Desk"}
      assert snapshot!(Team, team.id, cutoff!(ctx.org)).fields.name == {:submitted, "Front desk"}
    end

    test "a cancellation: the case is still running at the cutoff", ctx do
      instance = instance!(ctx.org)
      cutoff = cutoff!(ctx.org)
      update!(instance, :cancel, %{}, ctx.org)

      assert snapshot!(Instance, instance.id, cutoff).fields.status == {:known, :running}

      assert snapshot!(Instance, instance.id, cutoff!(ctx.org)).fields.status ==
               {:known, :cancelled}
    end

    test "a late arrival: an event dated before the cutoff but recorded after it", ctx do
      before = cutoff!(ctx.org)
      late = Ash.UUID.generate()
      plant!(ctx.org, Team, late, %{"name" => "Late"}, days_ago: 30)

      # The same instant asked again, with the late event now in the log: its own date is a
      # month before the cutoff.
      assert {:ok, again} = KnownAt.cutoff(before.instant, reader(ctx.org))
      assert again == before
      assert snapshot!(Team, late, again) == nil
      assert late not in ids(Team, again)

      assert snapshot!(Team, late, cutoff!(ctx.org)).fields.name == {:submitted, "Late"}
    end

    test "a backdated write to a known record stays out too", ctx do
      team = team!(ctx)
      cutoff = cutoff!(ctx.org)
      plant!(ctx.org, Team, team.id, %{"name" => "Backdated"}, days_ago: 30, type: "update")

      assert {:ok, ^cutoff} = KnownAt.cutoff(cutoff.instant, reader(ctx.org))
      assert snapshot!(Team, team.id, cutoff).fields.name == {:submitted, "Desk"}
    end

    test "an archiving destroy: the record is there at the cutoff and archived after it", ctx do
      team = team!(ctx)
      cutoff = cutoff!(ctx.org)

      team
      |> Ash.Changeset.for_destroy(:destroy, %{}, authorize?: false, tenant: ctx.org)
      |> Ash.destroy!()

      assert snapshot!(Team, team.id, cutoff).fields.archived_at == :never_written

      # A soft destroy leaves the row, so the mark is the attribute it wrote.
      later = snapshot!(Team, team.id, cutoff!(ctx.org))
      assert {:known, %DateTime{}} = later.fields.archived_at
      refute later.destroyed?
    end
  end

  test "a hard destroy marks the record destroyed, and a create after it starts afresh", ctx do
    id = Ash.UUID.generate()
    plant!(ctx.org, Team, id, %{"name" => "First", "description" => "Gone"})
    plant!(ctx.org, Team, id, %{}, type: "purge", action_type: "destroy")
    assert snapshot!(Team, id, cutoff!(ctx.org)).destroyed?

    plant!(ctx.org, Team, id, %{"name" => "Second"})
    again = snapshot!(Team, id, cutoff!(ctx.org))
    refute again.destroyed?
    assert again.fields.name == {:submitted, "Second"}
    assert again.fields.description == :never_written
  end

  describe "the digest" do
    test "is the same for the same cutoff after later events land, and moves with the cutoff",
         ctx do
      team = team!(ctx)
      cutoff = cutoff!(ctx.org)
      first = snapshot!(Team, team.id, cutoff)

      update!(team, :update, %{name: "Front desk"}, ctx.org)

      assert {:ok, ^cutoff} = KnownAt.cutoff(cutoff.instant, reader(ctx.org))
      assert snapshot!(Team, team.id, cutoff) == first
      refute snapshot!(Team, team.id, cutoff!(ctx.org)).digest == first.digest
    end

    test "survives the move to the archive" do
      # Its own tenant: the retention move takes only the chain's leading run of old events.
      org = Ash.UUID.generate()
      id = Ash.UUID.generate()
      plant!(org, Team, id, %{"name" => "Old"}, days_ago: 120)
      plant!(org, Team, Ash.UUID.generate(), %{"name" => "Young"})

      cutoff = cutoff!(org)
      before = KnownAt.snapshots(Team, cutoff, reader(org))
      assert {:ok, _steps} = Retention.archive()

      assert [[1]] =
               Repo.query!("SELECT count(*) FROM audit_events WHERE organization_id = $1", [
                 uuid(org)
               ]).rows

      assert {:ok, [_old, _young]} = before
      assert KnownAt.snapshots(Team, cutoff, reader(org)) == before
      assert KnownAt.cutoff(cutoff.instant, reader(org)) == {:ok, cutoff}
    end
  end

  describe "what the log cannot prove is unknown, with its reason" do
    test "a sensitive value, whose event says only that it was written", ctx do
      member = member!(ctx.admin, "Person #{System.unique_integer([:positive])}", [])

      # People are written outside any tenant, where nothing can be dated, so the event is
      # planted in this tenant's chain.
      plant!(ctx.org, User, member.user.id, %{"email" => nil}, type: "update")

      assert snapshot!(User, member.user.id, cutoff!(ctx.org)).fields.email ==
               {:unknown, :redacted}
    end

    test "every attribute a record's purged create would have set", ctx do
      id = Ash.UUID.generate()
      plant!(ctx.org, Team, id, %{"name" => "Renamed"}, type: "update")

      fields = snapshot!(Team, id, cutoff!(ctx.org)).fields
      assert fields.name == {:submitted, "Renamed"}
      assert fields.description == {:unknown, :history_incomplete}
    end

    test "what a write with no tenant left, until the tenant's chain writes it again", ctx do
      team = team!(ctx)
      before = cutoff!(ctx.org)

      Team
      |> Ash.get!(team.id, authorize?: false)
      |> Ash.Changeset.for_update(:update, %{name: "Renamed elsewhere"}, authorize?: false)
      |> Ash.update!()

      outside = cutoff!(ctx.org)
      assert outside.sequence == before.sequence
      assert snapshot!(Team, team.id, before).fields.name == {:submitted, "Desk"}
      assert snapshot!(Team, team.id, outside).fields.name == {:unknown, :outside_tenant}
      refute snapshot!(Team, team.id, outside).digest == snapshot!(Team, team.id, before).digest

      Team
      |> Ash.get!(team.id, authorize?: false, tenant: ctx.org)
      |> update!(:update, %{name: "Front desk"}, ctx.org)

      assert snapshot!(Team, team.id, cutoff!(ctx.org)).fields.name == {:submitted, "Front desk"}
    end

    test "what went with a chain's purged events", ctx do
      org = Ash.UUID.generate()
      [gone, kept] = [Ash.UUID.generate(), Ash.UUID.generate()]
      plant!(org, Team, gone, %{"name" => "Gone"}, days_ago: 500)
      plant!(org, Team, kept, %{"name" => "Old", "description" => "Old"}, days_ago: 500)
      plant!(org, Team, kept, %{"name" => "New"}, type: "update")
      plant!(org, TeamMembership, kept, %{}, changed: %{"team_id" => ctx.org})
      assert cutoff!(org).history == :complete

      assert {:ok, _archived} = Retention.archive()
      assert {:ok, _purged} = Retention.purge(days: 400)

      cutoff = cutoff!(org)
      assert cutoff.history == :purged
      assert snapshot!(Team, gone, cutoff) == nil

      fields = snapshot!(Team, kept, cutoff).fields
      assert fields.name == {:submitted, "New"}
      assert fields.description == {:unknown, :history_incomplete}

      # An upsert: the row it may have matched could be among the purged ones.
      fields = snapshot!(TeamMembership, kept, cutoff).fields
      assert fields.team_id == {:unknown, :upsert}
      assert fields.user_id == {:unknown, :history_incomplete}
    end

    test "what an upsert that matched would have inserted", ctx do
      team = team!(ctx)
      member = member!(ctx.admin, "Member #{System.unique_integer([:positive])}", [])
      input = %{user_id: member.user.id, team_id: team.id}

      membership = create!(TeamMembership, input, ctx.org)
      once = snapshot!(TeamMembership, membership.id, cutoff!(ctx.org))
      assert once.fields.user_id == {:known, member.user.id}

      assert create!(TeamMembership, input, ctx.org).id == membership.id
      twice = snapshot!(TeamMembership, membership.id, cutoff!(ctx.org))
      assert twice.fields.user_id == {:unknown, :upsert}
      assert twice.fields.id == {:known, membership.id}
    end

    test "a value that no longer fits its attribute", ctx do
      id = Ash.UUID.generate()
      plant!(ctx.org, Instance, id, %{}, changed: %{"status" => "a status since removed"})

      assert snapshot!(Instance, id, cutoff!(ctx.org)).fields.status == {:unknown, :uncastable}
    end

    test "never written is said apart from written as nil", ctx do
      id = Ash.UUID.generate()
      plant!(ctx.org, Team, id, %{"name" => "Desk", "description" => nil})
      fields = snapshot!(Team, id, cutoff!(ctx.org)).fields

      assert fields.description == {:submitted, nil}
      assert fields.archived_at == :never_written
    end
  end

  describe "refuses" do
    test "a chain with no tenant, which is in no commit order" do
      assert {:error, :no_commit_order} = KnownAt.cutoff(DateTime.utc_now(), reader(nil))
    end

    test "an instant that has not happened", ctx do
      tomorrow = DateTime.add(DateTime.utc_now(), 1, :day)
      assert {:error, :future} = KnownAt.cutoff(tomorrow, reader(ctx.org))
    end

    test "an instant before the log began, which is not the same as no records", ctx do
      last_year = DateTime.add(DateTime.utc_now(), -365, :day)
      assert {:error, :before_history} = KnownAt.cutoff(last_year, reader(ctx.org))

      assert {:error, :before_history} =
               KnownAt.cutoff(DateTime.utc_now(), reader(Ash.UUID.generate()))
    end

    test "a resource whose writes are not all in the log, or that has a second time axis", ctx do
      cutoff = cutoff!(ctx.org)

      assert {:error, :not_audited} =
               KnownAt.snapshots(AshEnterprise.Bpmn.ProcessEvent, cutoff, reader(ctx.org))

      # Its catalogue is seeded by an action that writes no events.
      assert {:error, :partly_audited} =
               KnownAt.snapshots(AshEnterprise.Security.RolePrivilege, cutoff, reader(ctx.org))

      assert {:error, :temporal} =
               KnownAt.snapshots(AshEnterprise.Mdm.SourceIdentity, cutoff, reader(ctx.org))
    end

    test "a reader without the audit grant", ctx do
      nobody = member!(ctx.admin, "No grant #{System.unique_integer([:positive])}", [])
      cutoff = cutoff!(ctx.org)

      assert {:error, %Ash.Error.Forbidden{}} =
               KnownAt.cutoff(DateTime.utc_now(), tenant: ctx.org, actor: nobody.actor)

      assert {:error, %Ash.Error.Forbidden{}} =
               KnownAt.snapshots(Team, cutoff, actor: nobody.actor)

      auditor =
        member!(ctx.admin, "Auditor #{System.unique_integer([:positive])}", [
          {EventLog, :read, :global}
        ])

      assert {:ok, [_ | _]} = KnownAt.snapshots(Team, cutoff, actor: auditor.actor)
    end
  end

  test "one tenant's cutoff never reads another tenant's records", ctx do
    other = Ash.UUID.generate()
    theirs = Ash.UUID.generate()
    plant!(other, Team, theirs, %{"name" => "Theirs"})

    assert theirs not in ids(Team, cutoff!(ctx.org))
    assert ids(Team, cutoff!(other)) == [theirs]
  end

  defp reader(org), do: [tenant: org, actor: SystemActor.process()]

  # Event ids carry milliseconds, so the cutoff and what follows it need a millisecond each.
  defp cutoff!(org) do
    Process.sleep(2)
    {:ok, cutoff} = KnownAt.cutoff(DateTime.utc_now(), reader(org))
    Process.sleep(2)
    cutoff
  end

  defp snapshot!(resource, id, cutoff) do
    {:ok, snapshot} = KnownAt.snapshot(resource, id, cutoff, actor: SystemActor.process())

    # The one-record read and the whole-resource read are the same fold.
    {:ok, all} = KnownAt.snapshots(resource, cutoff, actor: SystemActor.process())
    assert Enum.find(all, &(&1.record_id == id)) == snapshot
    snapshot
  end

  defp ids(resource, cutoff) do
    {:ok, snapshots} = KnownAt.snapshots(resource, cutoff, actor: SystemActor.process())
    Enum.map(snapshots, & &1.record_id)
  end

  @process """
  <?xml version="1.0" encoding="UTF-8"?>
  <bpmn:definitions xmlns:bpmn="http://www.omg.org/spec/BPMN/20100524/MODEL"
    id="definitions" targetNamespace="http://example.test">
    <bpmn:process id="known_at" isExecutable="true">
      <bpmn:startEvent id="start"><bpmn:outgoing>flow</bpmn:outgoing></bpmn:startEvent>
      <bpmn:sequenceFlow id="flow" sourceRef="start" targetRef="done" />
      <bpmn:endEvent id="done"><bpmn:incoming>flow</bpmn:incoming></bpmn:endEvent>
    </bpmn:process>
  </bpmn:definitions>
  """

  # A case with no tokens: these tests are about its record, not about running it.
  defp instance!(org) do
    definition =
      create!(Definition, %{key: "known.at", name: "Known at", xml: String.trim(@process)}, org)

    create!(
      Instance,
      %{
        definition_id: definition.id,
        process_key: "known.at",
        subject_type: inspect(Team),
        subject_id: Ash.UUID.generate(),
        execution_context: :live
      },
      org
    )
  end

  defp team!(ctx),
    do:
      create!(
        Team,
        %{name: "Desk", owning_business_unit_id: ctx.admin.user.owning_business_unit_id},
        ctx.org
      )

  defp create!(resource, input, org) do
    resource
    |> Ash.Changeset.for_create(:create, input, authorize?: false, tenant: org)
    |> Ash.create!()
  end

  defp update!(record, action, input, org) do
    record
    |> Ash.Changeset.for_update(action, input, authorize?: false, tenant: org)
    |> Ash.update!()
  end

  # An event as the log would hold it, where no action can be made to write it: dated in the
  # past, or describing a create that has since been purged.
  defp plant!(org, resource, record_id, data, opts \\ []) do
    type = Keyword.get(opts, :type, "create")

    Repo.query!(
      "INSERT INTO audit_events (record_id, metadata, occurred_at, resource, action, action_type, " <>
        "data, changed_attributes) " <>
        "VALUES ($1, $2, now() - make_interval(days => $3), $4, $5, $6, $7, $8)",
      [
        uuid(record_id),
        %{"organization_id" => org},
        Keyword.get(opts, :days_ago, 0),
        to_string(resource),
        type,
        Keyword.get(opts, :action_type, type),
        data,
        Keyword.get(opts, :changed, %{})
      ]
    )
  end

  defp uuid(value), do: Ecto.UUID.dump!(value)
end
