defmodule AshEnterprise.Induction.VerdictTest do
  @moduledoc """
  A person's verdict on a candidate and a case (`AshEnterprise.Induction.Verdict`): who may
  give one and read it, what a second one means, and that nothing that decides reads any.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import AshEnterprise.Test.InductionFixtures

  alias AshEnterprise.Induction.Verdict
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.{InductionCheckpoint, LawDetectorOutcome, ReviewQueue}

  @reason "SYNTHETIC: the pattern is too narrow"

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    walk = walk!(admin.tenant)
    %{admin: admin, walk: walk, reviewer: reviewer!(admin, "Reviewer")}
  end

  defp input(walk, extra \\ %{}) do
    Map.merge(
      %{
        space: "laws",
        run_ref: walk.run_ref,
        case_ref: walk.cases.todo.id,
        candidate_key: walk.keys.narrow,
        verdict: :reject,
        reason: @reason
      },
      extra
    )
  end

  defp give(member, walk, extra \\ %{}),
    do: SystemOne.record_induction_verdict(input(walk, extra), as(member))

  defp seen_by(member),
    do: SystemOne.list_induction_verdicts!([load: [:reason, :current?]] ++ as(member))

  defp stored(walk), do: Ash.read!(Verdict, authorize?: false, tenant: walk.tenant)

  defp refusal({:error, error}), do: Exception.message(error)

  describe "who may give one" do
    test "a person who can read the walk, in their own name", %{reviewer: reviewer, walk: walk} do
      assert {:ok, verdict} = give(reviewer, walk)
      assert {verdict.verdict, verdict.owner_id} == {:reject, reviewer.user.id}
      assert [%{reason: @reason, current?: true}] = seen_by(reviewer)
    end

    test "with a reason, and one of three words", %{reviewer: reviewer, walk: walk} do
      for wrong <- [%{reason: nil}, %{reason: "  "}, %{verdict: :maybe}, %{verdict: nil}],
          do: assert({:error, _refused} = give(reviewer, walk, wrong))

      for verdict <- [:confirm, :reject, :unsure],
          do: assert({:ok, %{verdict: ^verdict}} = give(reviewer, walk, %{verdict: verdict}))
    end

    test "on what the walk has, and nothing else", %{reviewer: reviewer, walk: walk} do
      assert refusal(give(reviewer, walk, %{candidate_key: "sha256:other"})) =~
               "names a candidate the walk does not have"

      # One that does not exist, one kept from the review, and another organization's.
      elsewhere = walk!(tenant!().tenant)

      for ref <- [Ash.UUID.generate(), walk.held_out.id, elsewhere.cases.todo.id],
          do:
            assert(
              refusal(give(reviewer, walk, %{case_ref: ref})) =~
                "names a case the walk does not have"
            )

      assert stored(walk) == []
    end

    test "not one who cannot read every case, nor the walk, nor another tenant's person", ctx do
      %{admin: admin, walk: walk} = ctx
      partial = walker!(admin, "One case")
      share_case!(partial, walk.cases.todo)
      assert refusal(give(partial, walk)) =~ "a case you may not read"

      blind =
        AshEnterprise.Test.DailyFixtures.member!(admin, "No walk", [
          {LawDetectorOutcome, :read, :global}
        ])

      assert refusal(give(blind, walk)) =~ "not found"
      assert {:error, _refused} = give(tenant!(), walk)
      assert stored(walk) == []
    end

    test "no machinery, and no agent as a person", %{reviewer: reviewer, walk: walk} do
      # Not by its policies either, whatever the action checks besides.
      for actor <- SystemActor.all(),
          do:
            refute(
              SystemOne.can_record_induction_verdict?(actor, input(walk), tenant: walk.tenant)
            )

      for actor <- SystemActor.all(),
          do:
            assert(
              {:error, _refused} =
                SystemOne.record_induction_verdict(input(walk), actor: actor, tenant: walk.tenant)
            )

      for inside <- [%{run_id: Ash.UUID.generate()}, %{invocation_id: Ash.UUID.generate()}],
          do:
            assert(
              {:error, _refused} =
                SystemOne.record_induction_verdict(
                  input(walk),
                  as(reviewer) ++ [context: %{shared: %{ash_agent: inside}}]
                )
            )

      assert stored(walk) == []
    end
  end

  describe "a second verdict" do
    test "by the same person is their opinion now, and the first stays", ctx do
      %{reviewer: reviewer, walk: walk} = ctx
      {:ok, first} = give(reviewer, walk)
      {:ok, second} = give(reviewer, walk, %{verdict: :confirm, reason: "SYNTHETIC: I was wrong"})
      {:ok, elsewhere} = give(reviewer, walk, %{case_ref: walk.cases.fixme.id})

      assert Map.new(seen_by(reviewer), &{&1.id, {&1.verdict, &1.current?}}) == %{
               first.id => {:reject, false},
               second.id => {:confirm, true},
               elsewhere.id => {:reject, true}
             }
    end

    test "by another person stands beside it", %{admin: admin, reviewer: reviewer, walk: walk} do
      {:ok, _verdict} = give(reviewer, walk)
      {:ok, _verdict} = give(admin, walk, %{verdict: :confirm})

      assert admin |> seen_by() |> Enum.map(&{&1.verdict, &1.current?}) |> Enum.sort() ==
               [confirm: true, reject: true]
    end

    test "is the only way to change one's mind: recording is the one write" do
      assert for(
               %{type: type, name: name} <- Ash.Resource.Info.actions(Verdict),
               do: {type, name}
             )
             |> Enum.reject(&match?({:read, _name}, &1)) == [create: :record]
    end
  end

  describe "who may read one" do
    test "its author and a grant, and nobody else", %{
      admin: admin,
      reviewer: reviewer,
      walk: walk
    } do
      {:ok, %{id: id}} = give(reviewer, walk)
      assert [%{id: ^id}] = seen_by(reviewer)
      assert [%{id: ^id}] = seen_by(admin)
      assert seen_by(reviewer!(admin, "Another reviewer")) == []
      assert seen_by(tenant!()) == []
    end

    test "not where the case or the walk is out of reach, listed or counted", ctx do
      %{admin: admin, reviewer: reviewer, walk: walk} = ctx
      {:ok, %{id: id}} = give(reviewer, walk)
      grant = {Verdict, :read, :global}

      without_case = walker!(admin, "Verdicts, no case", [grant])

      without_walk =
        AshEnterprise.Test.DailyFixtures.member!(admin, "Verdicts, no walk", [
          grant,
          {LawDetectorOutcome, :read, :global}
        ])

      for member <- [without_case, without_walk] do
        assert seen_by(member) == []
        assert Ash.count!(Verdict, as(member)) == 0
      end

      share_case!(without_case, walk.cases.todo)
      assert [%{id: ^id}] = seen_by(without_case)
      assert Ash.count!(Verdict, as(without_case)) == 1
    end
  end

  describe "it is advisory" do
    # Everything the application and its domain know of verdicts. A module that comes to read
    # one is not in this list, and fails here until somebody decides that it may.
    @may_name [
      AshEnterprise.Induction.Verdict,
      # The domain that registers it and defines its two functions.
      AshEnterprise.SystemOne,
      # Says that no address reaches one.
      AshEnterprise.Provenance.Registry
    ]

    test "no module that evaluates, authorizes, gates or searches names it" do
      {:ok, modules} = :application.get_key(:ash_enterprise, :modules)
      assert length(modules) > 500

      named =
        for module <- modules, names_a_verdict?(module), module not in @may_name, do: module

      # Its own derived modules (protocol implementations and the like) carry its name.
      assert Enum.reject(named, &String.contains?(inspect(&1), "Induction.Verdict")) == []

      # The scan sees a name when there is one.
      assert names_a_verdict?(AshEnterprise.SystemOne)
    end

    test "the order, the next case, the review queue and the search are the same with them",
         ctx do
      %{admin: admin, walk: walk} = ctx
      before = everything_that_decides(admin, walk)

      for verdict <- [:confirm, :reject, :unsure],
          key <- [walk.keys.narrow, walk.keys.wide],
          row <- Map.values(walk.cases),
          do:
            {:ok, _} =
              give(admin, walk, %{verdict: verdict, candidate_key: key, case_ref: row.id})

      assert everything_that_decides(admin, walk) == before
    end
  end

  # An atom used anywhere in a compiled module is in its atom table, and its table's name in a
  # raw query is in its literals.
  defp names_a_verdict?(module) do
    path = :ash_enterprise |> :code.lib_dir() |> Path.join("ebin/#{module}.beam") |> to_charlist()

    {:ok, {^module, [atoms: atoms]}} = :beam_lib.chunks(path, [:atoms])
    atoms = Enum.map(atoms, &elem(&1, 1))

    Verdict in atoms or :list_induction_verdicts in atoms or :list_induction_verdicts! in atoms or
      path |> literals() |> String.contains?("induction_verdicts")
  end

  defp literals(path) do
    case :beam_lib.chunks(path, [~c"LitT"], [:allow_missing_chunks]) do
      {:ok, {_module, [{_name, <<0::32, literals::binary>>}]}} -> literals
      {:ok, {_module, [{_name, <<_size::32, packed::binary>>}]}} -> :zlib.uncompress(packed)
      {:ok, {_module, [{_name, :missing_chunk}]}} -> ""
    end
  end

  # What a search decides is which keys it would not file again and which walks it opens.
  defp everything_that_decides(admin, walk) do
    args = %{space: "laws", run_ref: walk.run_ref}
    {:ok, queue} = SystemOne.review_queue(args, as(admin))
    {:ok, matrix} = SystemOne.candidate_outcomes(args, as(admin))
    {:ok, next} = SystemOne.most_informative_case(args, as(admin))

    {:ok, %{items: items}} =
      ReviewQueue.pending(kinds: [:induction_proposal], tenant: walk.tenant)

    plain = fn rows ->
      Enum.map(
        rows,
        &Map.take(&1, for(a <- Ash.Resource.Info.public_attributes(&1.__struct__), do: a.name))
      )
    end

    {plain.(queue), plain.(matrix), next, items, searched(walk)}
  end

  # The nightly pass, run in a transaction that is undone, so that it starts from the same
  # place each time.
  defp searched(%{tenant: tenant}) do
    {:error, found} =
      AshEnterprise.Repo.transaction(fn ->
        args = %{"date" => "2026-12-12", "tenant" => tenant}
        :ok = AshEnterprise.Induction.SleepWorker.perform(%Oban.Job{args: args})

        walks =
          InductionCheckpoint
          |> Ash.read!(authorize?: false, tenant: tenant)
          |> Enum.map(&{&1.space, &1.run_ref, &1.seed, &1.result_digest})
          |> Enum.sort()

        filed =
          AshEnterprise.SystemOne.LawProposal
          |> Ash.read!(authorize?: false, tenant: tenant)
          |> Enum.map(&{&1.detector_digest, &1.status, &1.held_out, &1.scores})
          |> Enum.sort()

        AshEnterprise.Repo.rollback({walks, filed})
      end)

    assert {[_ | _], _filed} = found
    found
  end

  test "its reason is sealed, and can be erased while the verdict stays", ctx do
    %{reviewer: reviewer, walk: walk} = ctx
    {:ok, verdict} = give(reviewer, walk)

    %{rows: [[sealed]]} =
      AshEnterprise.Repo.query!("SELECT encrypted_reason FROM induction_verdicts")

    for bytes <- [sealed, Base.decode64!(sealed)], do: refute(bytes =~ "too narrow")

    scope = Ash.get!(AshEnterprise.Erasure.Scope, verdict.erasure_scope_id, authorize?: false)

    scope
    |> Ash.Changeset.for_update(:shred, %{reason: "SYNTHETIC", confirm: scope.ref},
      authorize?: false
    )
    |> Ash.update!()

    assert [%{verdict: :reject, reason: reason}] = seen_by(reviewer)
    refute reason == @reason
  end
end
