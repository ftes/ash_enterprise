defmodule AshEnterprise.Durability.RowLockOrderTest do
  @moduledoc """
  A transaction that locks a row of its own and writes an audited one meets another writer of
  that row, which holds the tenant's audit lock already. Both take the audit lock first
  (`AshEnterprise.Audit.LockOrder`), so one waits for the other and both finish.

  Every interleaving is forced (`AshEnterprise.Durability.in_turn/3`): the first writer gets
  the audit lock while the second waits for it, so a second writer that had taken its row
  first would hold what the first one wants next.
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]

  alias AshEnterprise.Assistant.{Thread, Turn}
  alias AshEnterprise.Canonical.{Person, Task}
  alias AshEnterprise.Compliance
  alias AshEnterprise.Documents.PaperRun
  alias AshEnterprise.Erasure
  alias AshEnterprise.Erasure.LiveScope
  alias AshEnterprise.Execution.Changes.SealingScope
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.{CheckPipeline, TestKit}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Test.CertificationFixtures

  describe "a release candidate" do
    setup do
      ctx = CertificationFixtures.tenant!()
      ctx = Map.merge(ctx, %{qa: CertificationFixtures.qa!(ctx)})
      author = CertificationFixtures.qa!(ctx)

      candidate =
        CertificationFixtures.ingest!(ctx, CertificationFixtures.candidate("reviewable"), author)

      [item] = CertificationFixtures.items(candidate)
      Map.merge(ctx, %{candidate: candidate, item: item})
    end

    test "superseded while an item of it is decided: the decision is refused as stale", ctx do
      supersede = fn ->
        ctx.candidate
        |> Ash.Changeset.for_update(:supersede, %{}, actor: SystemActor.oban(), tenant: ctx.org)
        |> Ash.update()
      end

      decide = fn ->
        ctx.item
        |> Ash.Changeset.for_update(:admit, %{reason: "read the figure"},
          actor: ctx.qa,
          tenant: ctx.org
        )
        |> Ash.update()
      end

      {superseded, decided} = in_turn(ctx.org, supersede, decide)

      assert {:ok, %{status: :superseded}} = superseded
      assert {:error, error} = decided
      assert Exception.message(error) =~ "the decision is stale"
    end
  end

  describe "a policy" do
    setup do
      admin = tenant!(operator?: true)
      %{admin: admin, opts: [actor: admin.actor, tenant: admin.tenant]}
    end

    test "its version closed while the next is published: the next one is current", ctx do
      publish = &Compliance.publish_policy("acceptable-use", "Acceptable use", &1, ctx.opts)
      {:ok, first} = publish.("SYNTHETIC v1")

      {closed, published} =
        in_turn(
          ctx.admin.tenant,
          fn -> Compliance.supersede_policy(first, %{}, ctx.opts) end,
          fn -> publish.("SYNTHETIC v2") end
        )

      assert {:ok, %{superseded_at: %DateTime{}}} = closed
      assert {:ok, %{version: 2, superseded_at: nil}} = published
    end

    test "two publishes of one policy take turns", ctx do
      publish = fn content ->
        fn -> Compliance.publish_policy("acceptable-use", "Acceptable use", content, ctx.opts) end
      end

      {:ok, _first} = publish.("SYNTHETIC v1").()

      assert {{:ok, %{version: 2}}, {:ok, %{version: 3}}} =
               in_turn(ctx.admin.tenant, publish.("SYNTHETIC v2"), publish.("SYNTHETIC v3"))
    end
  end

  describe "a planning candidate" do
    setup do
      TestKit.publish_requirements!()
      w = TestKit.world!()
      TestKit.task!(w, "write", 60)
      {run, _payload} = TestKit.solved!(w)
      :ok = CheckPipeline.process(run)
      [candidate] = Planning.list_planning_candidates!(w.aopts)
      %{w: w, candidate: Planning.approve_planning_candidate!(candidate, %{}, w.aopts)}
    end

    test "rejected while it is applied: the apply is refused and writes nothing", %{
      w: w,
      candidate: candidate
    } do
      {rejected, applied} =
        in_turn(
          w.admin.tenant,
          fn -> Planning.reject_planning_candidate(candidate, %{}, w.aopts) end,
          fn -> Planning.apply_planning_candidate(candidate, %{}, w.aopts) end
        )

      assert {:ok, %{disposition: :rejected}} = rejected
      assert {:error, _moved} = applied
      assert Planning.get_planning_candidate!(candidate.id, w.aopts).disposition == :rejected

      for task <- Task.read!(w.aopts),
          do: assert(is_nil(task.scheduled_start_at))
    end

    test "one of its tasks edited while it is applied: the apply is refused", %{
      w: w,
      candidate: candidate
    } do
      [task] = Task.read!(w.aopts)

      {edited, applied} =
        in_turn(
          w.admin.tenant,
          fn -> Task.set_estimate_mine(task.id, 90, w.aopts) end,
          fn -> Planning.apply_planning_candidate(candidate, %{}, w.aopts) end
        )

      assert {:ok, %{}} = edited
      assert {:error, _drift} = applied
      assert Planning.get_planning_candidate!(candidate.id, w.aopts).freshness == :stale
    end
  end

  describe "a person is erased" do
    setup do
      %{operator: tenant!(operator?: true), unique: System.unique_integer([:positive])}
    end

    test "while they write in a thread of theirs: nothing lands under the shredded scope", ctx do
      member = member!(ctx.operator, "Member", [])
      opts = [actor: member.actor, tenant: member.tenant]
      {:ok, thread} = Thread.start("SYNTHETIC question", opts)

      {erased, turn} =
        in_turn(ctx.operator.tenant, fn -> erase(ctx, member.email) end, fn ->
          Turn.append(
            %{thread_id: thread.id, role: :user, content: "SYNTHETIC more", status: :complete},
            opts
          )
        end)

      assert {:ok, %{counts: %{"account_scopes" => 1}}} = erased
      assert {:error, error} = turn
      assert Exception.message(error) =~ "has been shredded"
      assert Turn.for_thread!(thread.id, authorize?: false, tenant: member.tenant) == []
    end

    test "while their address from before the seal is sealed: it is not sealed again", ctx do
      address = "row-lock-#{ctx.unique}@row-lock.synthetic.test"
      person = person!(ctx.operator, address)

      Repo.query!(
        "UPDATE canonical_people SET email = $2, email_bidx = NULL, encrypted_email = NULL " <>
          "WHERE id = $1",
        [Ecto.UUID.dump!(person.id), address]
      )

      person = Ash.reload!(person, authorize?: false, tenant: ctx.operator.tenant)

      seal = fn ->
        person
        |> Ash.Changeset.for_update(:seal_legacy, %{},
          tenant: ctx.operator.tenant,
          authorize?: false
        )
        |> Ash.update()
      end

      {erased, sealed} = in_turn(ctx.operator.tenant, fn -> erase(ctx, address) end, seal)

      assert {:ok, %{counts: %{"people" => 1}}} = erased
      assert {:error, _refused} = sealed

      %{rows: [[email, bidx, encrypted]]} =
        Repo.query!(
          "SELECT email::text, email_bidx, encrypted_email FROM canonical_people WHERE id = $1",
          [Ecto.UUID.dump!(person.id)]
        )

      assert {email, bidx} == {nil, nil}
      assert encrypted == nil
    end

    test "while a projection of theirs is written: it finds the scope shredded", ctx do
      member = member!(ctx.operator, "Member", [])
      scope = requests_scope!(member)

      project = fn ->
        LiveScope.run([scope.id], ctx.operator.tenant, fn live ->
          if MapSet.member?(live, scope.id),
            do: {:ok, person!(ctx.operator, "projected-#{ctx.unique}@row-lock.synthetic.test")},
            else: {:ok, :shredded}
        end)
      end

      {erased, projected} =
        in_turn(ctx.operator.tenant, fn -> erase(ctx, member.email) end, project)

      assert {:ok, %{counts: %{"account_scopes" => 1}}} = erased
      assert projected == {:ok, :shredded}
    end
  end

  # A person's scope is an audited record of no tenant, with an audit lock of its own: opening
  # one before the tenant's lock takes those two the other way round.
  describe "a person's scope is opened" do
    setup do
      %{operator: tenant!(operator?: true)}
    end

    test "for a new person, while another is erased: both do", ctx do
      [known, new] =
        for name <- ["known", "new"],
            do: "#{name}-#{System.unique_integer([:positive])}@row-lock.synthetic.test"

      person!(ctx.operator, known)

      {erased, landed} =
        in_turn(ctx.operator.tenant, fn -> erase(ctx, known) end, fn ->
          person!(ctx.operator, new)
        end)

      assert {:ok, %{counts: %{"people" => 1}}} = erased
      assert landed.erasure_scope_id
    end

    test "for a merged person's prior address, while a new person lands: both do", ctx do
      prior = "prior-#{System.unique_integer([:positive])}@row-lock.synthetic.test"
      merged = person!(ctx.operator, nil)

      Repo.query!("UPDATE canonical_people SET merge_provenance = $2 WHERE id = $1", [
        Ecto.UUID.dump!(merged.id),
        %{"prior_email" => prior}
      ])

      merged = Ash.reload!(merged, authorize?: false, tenant: ctx.operator.tenant)
      assert merged.erasure_scope_id == nil

      {_landed, sealed} =
        in_turn(
          ctx.operator.tenant,
          fn -> person!(ctx.operator, "new-" <> prior) end,
          fn ->
            merged
            |> Ash.Changeset.for_update(:seal_legacy, %{},
              tenant: ctx.operator.tenant,
              authorize?: false
            )
            |> Ash.update()
          end
        )

      assert {:ok, %{erasure_scope_id: scope_id, merge_provenance: provenance}} = sealed
      assert scope_id
      refute Map.has_key?(provenance, "prior_email")
      assert AshEnterprise.Canonical.PersonSeal.prior_email(provenance) == prior
    end
  end

  # The audit lock is one tenant's. A shred by someone of another tenant is held off, or
  # waited for, by the `FOR SHARE` on the scope's row alone.
  describe "a scope is shredded by another tenant, and not committed yet" do
    setup do
      operator = tenant!(operator?: true)
      other = tenant!([])
      member = member!(other, "Member", [])
      %{operator: operator, other: other, member: member, scope: requests_scope!(member)}
    end

    test "a turn sealed under it waits, and is refused", ctx do
      opts = [actor: ctx.member.actor, tenant: ctx.other.tenant]
      {:ok, thread} = Thread.start("SYNTHETIC question", opts)
      scope = Ash.get!(Erasure.Scope, thread.erasure_scope_id, authorize?: false)

      turn =
        before_commit(fn -> shred(%{ctx | scope: scope}) end, fn ->
          Turn.append(
            %{thread_id: thread.id, role: :user, content: "SYNTHETIC more", status: :complete},
            opts
          )
        end)

      assert {:error, error} = turn
      assert Exception.message(error) =~ "has been shredded"
      assert Turn.for_thread!(thread.id, authorize?: false, tenant: ctx.other.tenant) == []
    end

    test "a projection under it waits, and finds it shredded", ctx do
      projected =
        before_commit(fn -> shred(ctx) end, fn ->
          LiveScope.run([ctx.scope.id], ctx.other.tenant, &{:ok, MapSet.size(&1)})
        end)

      assert projected == {:ok, 0}
    end

    test "a person's address sealed under it waits, and is refused", ctx do
      address = "row-lock-#{System.unique_integer([:positive])}@row-lock.synthetic.test"
      person = person!(ctx.other, address)
      scope = Ash.get!(Erasure.Scope, person.erasure_scope_id, authorize?: false)

      again =
        before_commit(fn -> shred(%{ctx | scope: scope}) end, fn ->
          try do
            {:ok, person!(ctx.other, address)}
          rescue
            error -> {:error, error}
          end
        end)

      assert {:error, error} = again
      assert Exception.message(error) =~ "has been shredded"
    end
  end

  describe "a scope with an issued document is shredded" do
    setup do
      operator = tenant!(operator?: true)
      member = member!(operator, "Member", [])
      scope = requests_scope!(member)
      {:ok, thread} = Thread.start("SYNTHETIC", actor: member.actor, tenant: member.tenant)
      run = document!(member, scope)
      %{operator: operator, member: member, scope: scope, thread: thread, run: run}
    end

    test "while a transaction that wrote already seals under it: neither is lost", ctx do
      # An audited write, and then one sealed under the scope, as a run's step does.
      seal = fn ->
        Repo.transaction(fn ->
          person!(ctx.operator, nil)

          LiveScope.run([ctx.scope.id], ctx.operator.tenant, fn live ->
            {:ok, MapSet.member?(live, ctx.scope.id)}
          end)
        end)
      end

      assert {{:ok, {:ok, true}}, {:ok, %{status: :shredded}}} =
               in_turn(ctx.operator.tenant, seal, fn -> shred(ctx) end)

      assert is_nil(
               Ash.reload!(ctx.run, authorize?: false, tenant: ctx.operator.tenant).document_version_id
             )
    end

    test "while one is issued under it in another tenant: the shred is refused whole", ctx do
      other = tenant!([])
      shred = fn -> shred(ctx) end

      # The first tenant's write only says when this one has been issued.
      issue = fn ->
        issued = document!(other, ctx.scope)
        person!(ctx.operator, nil)
        issued
      end

      {refused, issued} = in_turn(ctx.operator.tenant, shred, issue)

      assert {:error, error} = refused
      assert Exception.message(error) =~ "shred it again"

      assert Ash.reload!(ctx.run, authorize?: false, tenant: ctx.operator.tenant).document_version_id

      assert Ash.reload!(issued, authorize?: false, tenant: other.tenant).document_version_id

      assert {:ok, %{status: :shredded}} = shred(ctx)

      for {run, tenant} <- [{ctx.run, ctx.operator.tenant}, {issued, other.tenant}],
          do:
            assert(
              is_nil(Ash.reload!(run, authorize?: false, tenant: tenant).document_version_id)
            )
    end
  end

  defp shred(ctx) do
    Erasure.shred_scope(ctx.scope, ctx.scope.ref, "SYNTHETIC row lock test",
      actor: ctx.operator.actor
    )
  end

  defp erase(ctx, email) do
    Erasure.erase_person(email, email, "SYNTHETIC row lock test",
      actor: ctx.operator.actor,
      tenant: ctx.operator.tenant
    )
  end

  defp requests_scope!(member) do
    Erasure.ensure_scope!(:data_subject, SealingScope.scope_ref(member.user.id), %{},
      actor: SystemActor.system()
    )
  end

  defp person!(%{user: user, tenant: tenant}, email) do
    Person
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      %{
        owner_id: user.id,
        owner_type: :user,
        owning_user_id: user.id,
        owning_business_unit_id: user.owning_business_unit_id,
        email: email,
        name: "SYNTHETIC person",
        statement_source: "row_lock_order_test",
        statement_observed_at: DateTime.utc_now()
      },
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!(upsert?: true, upsert_identity: :unique_email_bidx, upsert_fields: [:name])
  end

  # A run as `issue` leaves it, with its bytes in the evidence store and nothing rendered.
  defp document!(member, scope) do
    bytes = "SYNTHETIC document #{System.unique_integer([:positive])}"
    sha256 = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

    {:ok, version} =
      AshEvidence.Domain.ingest_document("application/pdf", bytes, sha256, tenant: member.tenant)

    Ash.Seed.seed!(
      PaperRun,
      %{
        document_kind: "activity_summary",
        erasure_scope_id: scope.id,
        document_version_id: version.id,
        organization_id: member.tenant,
        owner_id: member.user.id,
        owner_type: :user,
        owning_user_id: member.user.id,
        owning_business_unit_id: member.user.owning_business_unit_id
      },
      tenant: member.tenant
    )
  end
end
