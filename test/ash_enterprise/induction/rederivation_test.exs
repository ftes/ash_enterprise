defmodule AshEnterprise.Induction.RederivationTest do
  @moduledoc """
  A deliberate new search for one refuted candidate (`AshEnterprise.Induction.Rederivation`):
  what it sets aside, what it leaves, and who may ask for it.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import AshEnterprise.Test.InductionFixtures
  import Ecto.Query, only: [from: 2]

  require Ash.Query

  alias AshEnterprise.Induction.{LawOutcomes, Rederivation, RederiveWorker, Refutations}
  alias AshEnterprise.Induction.SleepWorker
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.{InductionCheckpoint, InductionRefutation, LawProposal}

  @law "01"

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    # The same corpus in two tenants. What the pass files in one is what it would file in the
    # other, whose refutation of it was recorded first.
    other = tenant!()
    corpus!(other.tenant)
    pass!(other.tenant, "2026-12-12")
    [%{detector_digest: key}] = proposals(other.tenant)

    admin = tenant!()
    corpus!(admin.tenant)

    refutation =
      Refutations.record!("laws", key, "case-1", tenant: admin.tenant, reason: "SYNTHETIC")

    pass!(admin.tenant, "2026-12-12")

    %{admin: admin, other: other, tenant: admin.tenant, key: key, refutation: refutation}
  end

  # One text everywhere, so that every proposer move lands on the same candidate.
  defp corpus!(tenant) do
    names = for n <- 1..40, do: "lib/rederive_#{n}.ex"
    sides = LawOutcomes.split_files(names)
    seen = Enum.find(names, &(sides[&1] == :optimise))
    held_out = Enum.find(names, &(sides[&1] == :calibration))

    for {file, text, outcome} <- [
          {seen, "TODO", :hit},
          {held_out, "TODO", :hit},
          {seen, "# TODO: later", :miss}
        ],
        do: LawOutcomes.record_outcome!(@law, file, text, outcome, tenant: tenant)
  end

  defp pass!(tenant, date),
    do: :ok = SleepWorker.perform(%Oban.Job{args: %{"date" => date, "tenant" => tenant}})

  defp proposals(tenant), do: Ash.read!(LawProposal, authorize?: false, tenant: tenant)
  # As if nothing had been filed yet: a proposal has no destroy.
  defp forget_proposals!(tenant) do
    {1, _rows} =
      AshEnterprise.Repo.delete_all(from(p in LawProposal, where: p.organization_id == ^tenant))
  end

  defp refutations(tenant), do: Ash.read!(InductionRefutation, authorize?: false, tenant: tenant)

  defp ask(member, key, extra \\ %{}) do
    %{space: "laws", reviewed_run_ref: "sleep-2026-12-12-laws-#{@law}", candidate_key: key}
    |> Map.merge(extra)
    |> SystemOne.rederive_candidate(as(member))
  end

  defp run!(row), do: perform_job(RederiveWorker, %{id: row.id, tenant: row.organization_id})

  defp refusal({:error, error}), do: Exception.message(error)

  test "the nightly search does not file a refuted candidate; a person's new search does", ctx do
    %{admin: admin, tenant: tenant, key: key, refutation: refutation} = ctx
    assert proposals(tenant) == []

    assert {:ok, row} = ask(admin, key)
    assert row.owner_id == admin.user.id
    assert_enqueued(worker: RederiveWorker, args: %{id: row.id, tenant: tenant})
    # Asking files nothing by itself.
    assert proposals(tenant) == []

    assert :ok = run!(row)
    assert [%{detector_digest: ^key, status: :proposed} = proposal] = proposals(tenant)
    assert proposal.proposer =~ "rederive #{row.id}"
    assert proposal.held_out["precision"] == 1.0

    # It is a walk like any other, and can be reviewed as one.
    {:ok, row} = SystemOne.get_induction_rederivation(row.id, [load: :run_ref] ++ as(admin))

    assert {:ok, [%{run_ref: run_ref} | _]} =
             SystemOne.review_queue(%{space: "laws", run_ref: row.run_ref}, as(admin))

    assert run_ref == row.run_ref

    # The refutation is as it was.
    assert refutations(tenant) == [
             Ash.get!(InductionRefutation, refutation.id, authorize?: false, tenant: tenant)
           ]

    assert hd(refutations(tenant)).inserted_at == refutation.inserted_at
  end

  test "the next nightly search applies the refutation again", ctx do
    %{admin: admin, tenant: tenant, key: key} = ctx
    {:ok, row} = ask(admin, key)
    :ok = run!(row)
    forget_proposals!(tenant)

    pass!(tenant, "2026-12-13")
    assert proposals(tenant) == []
  end

  test "a retry files once, also when the walk had finished before", ctx do
    %{admin: admin, tenant: tenant, key: key} = ctx
    {:ok, row} = ask(admin, key)
    assert :ok = run!(row)
    forget_proposals!(tenant)

    # The walk is done and nothing is filed, as after a stop between the two.
    assert :ok = run!(row)
    assert [_one] = proposals(tenant)
    assert :ok = run!(row)
    assert [_one] = proposals(tenant)
  end

  test "only the candidate asked for is searched again", ctx do
    %{admin: admin, tenant: tenant, key: key} = ctx
    {:ok, row} = ask(admin, key)
    # A search that comes back with other candidates files none of them.
    other = %{row | candidate_key: "sha256:another"}

    {:ok, reviewed} =
      SystemOne.induction_checkpoint_for_ref("laws", row.reviewed_run_ref,
        authorize?: false,
        tenant: tenant
      )

    other = Ash.load!(other, :run_ref, authorize?: false, tenant: tenant)
    assert {:ok, :not_found} = SleepWorker.rederive(other, reviewed, tenant)
    assert proposals(tenant) == []
  end

  test "a candidate that does not clear the bar is not filed", ctx do
    %{admin: admin, tenant: tenant, key: key} = ctx

    # Held-out lines it matches and should not.
    names = for n <- 1..40, do: "lib/rederive_#{n}.ex"
    sides = LawOutcomes.split_files(names)

    for file <- names |> Enum.filter(&(sides[&1] == :calibration)) |> Enum.take(4),
        do: LawOutcomes.record_outcome!(@law, file, "TODO", :miss, tenant: tenant)

    {:ok, row} = ask(admin, key)
    assert :ok = run!(row)
    assert proposals(tenant) == []
  end

  test "a candidate a person rejected stays rejected", ctx do
    %{admin: admin, tenant: tenant, key: key} = ctx
    {:ok, row} = ask(admin, key)
    :ok = run!(row)
    [proposal] = proposals(tenant)

    proposal
    |> Ash.Changeset.for_update(:reject, %{}, as(admin))
    |> Ash.update!()

    {:ok, again} = ask(admin, key)
    assert :ok = run!(again)
    assert [%{status: :rejected}] = proposals(tenant)
  end

  describe "who may" do
    test "whoever may open a walk, and not who may only read one", %{admin: admin, key: key} do
      reader = reviewer!(admin, "Reader")
      assert {:error, _refused} = ask(reader, key)

      opener = reviewer!(admin, "Opener", [{InductionCheckpoint, :create, :global}])
      assert {:ok, row} = ask(opener, key)

      # Reading one follows the walks.
      assert {:ok, _row} = SystemOne.get_induction_rederivation(row.id, as(reader))
      nobody = AshEnterprise.Test.DailyFixtures.member!(admin, "Nobody", [])
      assert {:error, _not_found} = SystemOne.get_induction_rederivation(row.id, as(nobody))
    end

    test "only who can read the walk whole", %{admin: admin, key: key, tenant: tenant} do
      opener = walker!(admin, "No cases", [{InductionCheckpoint, :create, :global}])
      assert refusal(ask(opener, key)) =~ "a case you may not read"
      assert Ash.read!(Rederivation, authorize?: false, tenant: tenant) == []
      refute_enqueued(worker: RederiveWorker)
    end

    test "nobody in another organization", %{other: other, key: key} do
      stranger = tenant!()
      assert refusal(ask(stranger, key)) =~ "not found"
      # Where the candidate is not refuted there is nothing to set aside: a refutation in one
      # organization is not seen in another.
      assert refusal(ask(other, key)) =~ "no recorded refutation"
    end

    test "no machinery, and no agent as a person", %{admin: admin, key: key, tenant: tenant} do
      input = %{space: "laws", reviewed_run_ref: "sleep-2026-12-12-laws-01", candidate_key: key}

      for actor <- SystemActor.all(),
          do:
            assert(
              {:error, _refused} =
                SystemOne.rederive_candidate(input, actor: actor, tenant: tenant)
            )

      for actor <- SystemActor.all(),
          do: refute(SystemOne.can_rederive_candidate?(actor, input, tenant: tenant))

      inside = %{shared: %{ash_agent: %{run_id: Ash.UUID.generate()}}}

      assert {:error, _refused} =
               SystemOne.rederive_candidate(input, as(admin) ++ [context: inside])

      assert Ash.read!(Rederivation, authorize?: false, tenant: tenant) == []
    end
  end

  test "a candidate the walk does not have is refused", %{admin: admin} do
    assert refusal(ask(admin, "sha256:none")) =~ "names a candidate the walk does not have"
  end

  test "the request is written once" do
    assert for(
             %{type: type, name: name} <- Ash.Resource.Info.actions(Rederivation),
             do: {type, name}
           )
           |> Enum.reject(&match?({:read, _name}, &1)) == [create: :rederive]
  end
end
