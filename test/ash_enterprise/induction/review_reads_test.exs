defmodule AshEnterprise.Induction.ReviewReadsTest do
  @moduledoc """
  The reads a finished walk is reviewed on: the queue of its cases
  (`AshEnterprise.Induction.ReviewCase`), its candidates by its cases
  (`AshEnterprise.Induction.CandidateOutcome`) and the case that would tell most
  (`AshEnterprise.Induction.NextEvidence`). What they say, and to whom.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import AshEnterprise.Test.InductionFixtures

  alias AshEnterprise.Induction.{CandidateOutcome, GateOutcomes, Refutations, ReviewCase}
  alias AshEnterprise.Induction.{GateSnapshot, GateSpace, LawOutcomes}
  alias AshEnterprise.SystemOne
  alias AshEnterprise.SystemOne.{GateCallOutcome, LawDetectorOutcome, LawProposal}

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    walk = walk!(admin.tenant)
    %{admin: admin, walk: walk, reviewer: reviewer!(admin, "Reviewer")}
  end

  defp queue(member, args \\ %{}),
    do: SystemOne.review_queue(Map.merge(%{space: "laws"}, args), as(member))

  defp matrix(member, args \\ %{}),
    do: SystemOne.candidate_outcomes(Map.merge(%{space: "laws"}, args), as(member))

  defp next(member, args \\ %{}),
    do: SystemOne.most_informative_case(Map.merge(%{space: "laws"}, args), as(member))

  defp reads(member, args \\ %{}),
    do: [queue(member, args), matrix(member, args), next(member, args)]

  defp cell(cells, walk, candidate, case_name) do
    Enum.find(cells, fn cell ->
      cell.candidate_key == walk.keys[candidate] and cell.case_ref == walk.cases[case_name].id
    end)
  end

  defp refusal({:error, error}), do: Exception.message(error)

  describe "the queue" do
    test "is the walk's cases, the most disputed first", %{reviewer: reviewer, walk: walk} do
      assert {:ok, [first | _] = rows} = queue(reviewer)
      assert MapSet.new(rows, & &1.case_ref) == MapSet.new(Map.values(walk.cases), & &1.id)

      # `todo` is the one case the two patterns answer differently.
      assert first.case_ref == walk.cases.todo.id
      assert first.text == "# TODO later"
      assert first.run_ref == walk.run_ref
      entropies = Enum.map(rows, & &1.disagreement_entropy)
      assert entropies == Enum.sort(entropies, :desc)
      assert hd(entropies) > Enum.at(entropies, 1)
      refute Enum.any?(rows, & &1.calibrated?)

      # Equal entropies are ordered by the case, so the order is the same every time.
      assert {:ok, again} = queue(reviewer)
      assert Enum.map(again, & &1.case_ref) == Enum.map(rows, & &1.case_ref)
    end

    test "says what was recorded, and whether a person did", %{reviewer: reviewer, walk: walk} do
      {:ok, rows} = queue(reviewer)
      said = Map.new(rows, &{&1.case_ref, {&1.recorded, &1.status}})

      assert said == %{
               walk.cases.inspect.id => {"match", :settled},
               walk.cases.spec.id => {"no_match", :settled},
               walk.cases.todo.id => {"match", :open},
               walk.cases.fixme.id => {"match", :open}
             }
    end

    test "a candidate that cannot be evaluated is in no answer", %{reviewer: reviewer} do
      {:ok, [first | _]} = queue(reviewer)

      assert Enum.map(first.posterior_summary, & &1.answer) |> Enum.sort() ==
               ["match", "no_match", nil] |> Enum.sort()

      silent = Enum.find(first.posterior_summary, &(&1.answer == nil))
      assert silent.candidates == 1
      assert_in_delta silent.share, first.dummy_share, 1.0e-12
      assert first.dummy_share > 0.1
      assert_in_delta Enum.sum(Enum.map(first.posterior_summary, & &1.share)), 1.0, 1.0e-9
    end

    test "the held-out side is in no read", %{reviewer: reviewer, walk: walk} do
      {:ok, rows} = queue(reviewer)
      {:ok, cells} = matrix(reviewer)
      refute walk.held_out.id in Enum.map(rows ++ cells, & &1.case_ref)
      refute inspect({rows, cells}, limit: :infinity) =~ "held out"
    end
  end

  describe "the matrix" do
    test "has a cell for every candidate and case, the best candidate first", ctx do
      %{reviewer: reviewer, walk: walk} = ctx
      {:ok, cells} = matrix(reviewer)
      assert length(cells) == 12

      assert cells |> Enum.map(&{&1.rank, &1.candidate_key}) |> Enum.uniq() == [
               {1, walk.keys.narrow},
               {2, walk.keys.wide},
               {3, walk.keys.broken}
             ]
    end

    test "says how an answer stands to the recorded one", %{reviewer: reviewer, walk: walk} do
      {:ok, cells} = matrix(reviewer)

      state = fn candidate, name ->
        cell = cell(cells, walk, candidate, name)
        {cell.text, cell.state}
      end

      assert state.(:narrow, :inspect) == {"match", :agrees}
      assert state.(:narrow, :spec) == {"no_match", :agrees}
      # An open case is recorded, but by a detector: an answer to it is neither right nor wrong.
      assert state.(:wide, :todo) == {"match", :proposed}
      assert state.(:narrow, :todo) == {"no_match", :proposed}
    end

    test "a candidate that says otherwise than a person settled contradicts it", ctx do
      %{reviewer: reviewer, walk: walk} = ctx
      files = LawOutcomes.split_files(for n <- 1..60, do: "lib/other_#{n}.ex")
      {file, _side} = Enum.find(files, fn {_file, side} -> side == :optimise end)

      row =
        LawOutcomes.record_outcome!("01", file, "IO.ANSI.red()", :miss, tenant: walk.tenant)

      {:ok, cells} = matrix(reviewer, %{case_refs: [row.id]})
      assert Enum.map(cells, & &1.state) == [:contradicts, :contradicts, :unknown]
    end

    test "no answer is unknown, with no mark for or against", %{reviewer: reviewer, walk: walk} do
      {:ok, cells} = matrix(reviewer)

      for name <- Map.keys(walk.cases) do
        cell = cell(cells, walk, :broken, name)
        assert {cell.text, cell.state} == {nil, :unknown}
        refute :evaluated in cell.assurance
        assert :recorded in cell.assurance
      end
    end

    test "gives what stands behind a cell, and where it comes from", ctx do
      %{reviewer: reviewer, walk: walk} = ctx

      refuted =
        Refutations.record!("laws", walk.keys.narrow, walk.cases.todo.id, tenant: walk.tenant)

      {:ok, cells} = matrix(reviewer)

      cell = cell(cells, walk, :narrow, :todo)
      assert cell.refuted and cell.candidate_refuted
      assert cell.assurance == [:evaluated, :recorded]
      assert cell.receipt.refutation_ids == [refuted.id]
      assert cell.receipt.result_digest == "sha256:result"
      assert cell.receipt.case_digest == walk.cases.todo.line_digest

      # The refutation is by one case; the candidate is refuted everywhere, and still here.
      elsewhere = cell(cells, walk, :narrow, :inspect)
      assert {elsewhere.refuted, elsewhere.candidate_refuted} == {false, true}
      assert elsewhere.assurance == [:evaluated, :recorded, :settled]
      refute cell(cells, walk, :wide, :todo).candidate_refuted
    end

    test "says how a candidate's proposal stands, to whom may read proposals", ctx do
      %{admin: admin, reviewer: reviewer, walk: walk} = ctx

      proposal =
        LawProposal
        |> Ash.Changeset.for_create(:propose, %{
          law_id: "01",
          detector: %{
            "law_id" => "01",
            "kind" => "line",
            "tier" => "likely",
            "pattern" => "IO",
            "paths" => []
          },
          corpus_digest: "sha256:corpus",
          held_out: %{"precision" => 1.0, "n" => 3},
          proposer: "test",
          search_seed: 7,
          search_stats: %{},
          scores: %{}
        })
        |> Ash.create!(tenant: walk.tenant, authorize?: false)

      # The key a walk's candidate has here is the one its proposal is filed under.
      assert proposal.detector_digest == walk.keys.narrow

      {:ok, cells} = matrix(admin)
      assert cell(cells, walk, :narrow, :todo).filed == :proposed
      assert cell(cells, walk, :wide, :todo).filed == nil

      {:ok, cells} = matrix(reviewer)
      assert cell(cells, walk, :narrow, :todo).filed == nil
    end

    test "can be asked for some cases, and only the walk's", ctx do
      %{reviewer: reviewer, walk: walk} = ctx
      {:ok, cells} = matrix(reviewer, %{case_refs: [walk.cases.todo.id]})
      assert Enum.map(cells, & &1.case_ref) == List.duplicate(walk.cases.todo.id, 3)

      absent = refusal(matrix(reviewer, %{case_refs: [Ash.UUID.generate()]}))
      assert absent =~ "names a case the walk does not have"
      # A held-out case is not the walk's, and is refused in the same words.
      held_out = refusal(matrix(reviewer, %{case_refs: [walk.held_out.id]}))
      assert held_out =~ "names a case the walk does not have"
    end
  end

  describe "the case that would tell most" do
    test "is the open one the candidates split over", %{reviewer: reviewer, walk: walk} do
      assert {:ok, found} = next(reviewer)
      assert found.case_ref == walk.cases.todo.id
      assert found.none_because == nil
      assert found.expected_entropy < found.current_entropy
    end

    test "is none when the candidates agree on every open case", ctx do
      %{admin: admin, walk: walk} = ctx
      # Reviewed, `todo` is open no more.
      LawDetectorOutcome
      |> Ash.get!(walk.cases.todo.id, authorize?: false, tenant: walk.tenant)
      |> Ash.destroy!(action: :destroy, authorize?: false, tenant: walk.tenant)

      assert {:ok, %{case_ref: nil, none_because: :no_case_tells_them_apart}} = next(admin)

      LawDetectorOutcome
      |> Ash.get!(walk.cases.fixme.id, authorize?: false, tenant: walk.tenant)
      |> Ash.destroy!(action: :destroy, authorize?: false, tenant: walk.tenant)

      assert {:ok, %{case_ref: nil, none_because: :no_open_case}} = next(admin)
    end
  end

  describe "who may" do
    test "a reader of some of the cases is told nothing of the walk", ctx do
      %{admin: admin, walk: walk} = ctx
      member = walker!(admin, "Some cases")
      {last, others} = walk.cases |> Map.to_list() |> List.pop_at(0)
      for {_name, row} <- others, do: share_case!(member, row)

      for answer <- reads(member) do
        message = refusal(answer)
        assert message =~ "names a walk over a case you may not read"
        # Not which case, what it says, or how many there are.
        for {_name, row} <- walk.cases do
          refute message =~ row.id
          refute message =~ row.line_text
        end
      end

      # Whoever may read three of the four is told what whoever may read none is.
      none = walker!(admin, "No cases")
      assert Enum.map(reads(member), &refusal/1) == Enum.map(reads(none), &refusal/1)

      # Nor does asking for the readable ones alone give their answers away.
      {_name, readable} = hd(others)
      assert {:error, _refused} = matrix(member, %{case_refs: [readable.id]})

      # With the last case shared the walk is whole. The held-out case is not asked about.
      {_name, row} = last
      share_case!(member, row)
      assert [{:ok, [_ | _]}, {:ok, [_ | _]}, {:ok, %{}}] = reads(member)
    end

    test "a walk that cannot be read is a walk that does not exist", ctx do
      %{admin: admin, reviewer: reviewer, walk: walk} = ctx

      blind =
        AshEnterprise.Test.DailyFixtures.member!(admin, "Cases only", [
          {LawDetectorOutcome, :read, :global}
        ])

      for {unreadable, absent} <-
            Enum.zip(reads(blind, %{run_ref: walk.run_ref}), reads(reviewer, %{run_ref: "none"})) do
        assert neutral(refusal(unreadable), walk.run_ref) == neutral(refusal(absent), "none")
        assert refusal(unreadable) =~ "not found"
      end
    end

    test "another organization's is not found, named or not", %{walk: walk} do
      stranger = tenant!()

      for answer <- reads(stranger) ++ reads(stranger, %{run_ref: walk.run_ref}),
          do: assert(refusal(answer) =~ "not found")
    end

    test "the stored result holds every candidate, and no person reads it", ctx do
      %{admin: admin, reviewer: reviewer, walk: walk} = ctx

      for member <- [admin, reviewer] do
        {:ok, row} = SystemOne.induction_checkpoint_for_ref("laws", walk.run_ref, as(member))
        assert %Ash.ForbiddenField{} = row.state
        assert row.result_digest == "sha256:result"
      end

      {:ok, row} =
        SystemOne.induction_checkpoint_for_ref("laws", walk.run_ref,
          actor: AshEnterprise.Platform.SystemActor.process(),
          tenant: walk.tenant
        )

      assert %{"evaluated" => [_ | _]} = row.state
    end

    test "nobody without an actor", %{walk: walk} do
      for read <- [&SystemOne.review_queue/2, &SystemOne.candidate_outcomes/2],
          do:
            assert(
              {:error, %Ash.Error.Forbidden{}} = read.(%{space: "laws"}, tenant: walk.tenant)
            )
    end
  end

  describe "which walk" do
    test "the latest finished one, or the one named", %{reviewer: reviewer, walk: walk} do
      save!(walk.tenant, "walk-2", :running, %{evaluated: []})
      assert {:ok, [%{run_ref: "walk-1"} | _]} = queue(reviewer)
      assert refusal(queue(reviewer, %{run_ref: "walk-2"})) =~ "not found"

      walk3 =
        Map.new(~w(candidate key proposer total_score error_score complexity_score)a, fn
          :candidate -> {:candidate, candidate("TODO")}
          :proposer -> {:proposer, "fixture"}
          :key -> {:key, "unused"}
          score -> {score, 1.0}
        end)

      save!(walk.tenant, "walk-3", :completed, %{evaluated: [walk3]})
      assert {:ok, [%{run_ref: "walk-3"} | _]} = queue(reviewer)
      assert {:ok, [%{run_ref: "walk-1"} | _]} = queue(reviewer, %{run_ref: "walk-1"})
    end

    test "a space that keeps no walk, and a result that cannot be read, say so", ctx do
      %{reviewer: reviewer, walk: walk} = ctx

      for answer <- reads(reviewer, %{space: "rules_separator"}),
          do: assert(refusal(answer) =~ "keeps no walk to review")

      for {state, n} <-
            Enum.with_index([%{}, %{evaluated: []}, %{evaluated: [%{total_score: 1.0}]}]) do
        save!(walk.tenant, "bad-#{n}", :completed, state)

        assert refusal(queue(reviewer, %{run_ref: "bad-#{n}"})) =~ "stored result cannot be read"
      end
    end
  end

  test "the gate's walks are reviewed the same way", %{admin: admin, walk: walk} do
    {:ok, root} = GateOutcomes.root_model()
    sessions = for n <- 1..40, do: "session-#{n}"
    sides = GateOutcomes.split_sessions(Enum.map(sessions, &%{session_ref: &1}))
    session = Enum.find(sessions, &(sides[&1] == :optimise))

    call =
      GateOutcomes.record_outcome!(
        %{
          tool: "bash",
          command_input: "git status",
          path: "",
          session_ref: session,
          settled: :approved
        },
        tenant: walk.tenant
      )

    state =
      GateSnapshot.encode(%{
        evaluated: [
          %{
            candidate: root,
            key: GateSpace.canonical_key(root),
            proposer: :root,
            total_score: 1.0,
            error_score: 1.0,
            complexity_score: 0.0
          }
        ]
      })

    AshEnterprise.SystemOne.InductionCheckpoint
    |> Ash.Changeset.for_create(:open, %{space: "gate", run_ref: "gate-1", seed: 1})
    |> Ash.create!(authorize?: false, tenant: walk.tenant)
    |> Ash.Changeset.for_update(:save, %{
      generation: 1,
      state: state,
      status: :completed,
      stop_reason: "x",
      result_digest: "sha256:x"
    })
    |> Ash.update!(authorize?: false, tenant: walk.tenant)

    assert {:ok, [row]} = queue(admin, %{space: "gate"})

    assert {row.case_ref, row.text, row.recorded, row.status} ==
             {call.id, "git status", "allow", :settled}

    assert {:ok, [cell]} = matrix(admin, %{space: "gate"})
    assert cell.candidate_key == GateSpace.canonical_key(root)
    assert cell.state in [:agrees, :contradicts, :unknown]
    assert {:ok, %{none_because: :no_open_case}} = next(admin, %{space: "gate"})

    # The law walk's reader may read this walk, and not its call.
    reviewer = reviewer!(admin, "Laws only")
    assert refusal(queue(reviewer, %{space: "gate"})) =~ "a case you may not read"

    share_case!(
      reviewer,
      Ash.get!(GateCallOutcome, call.id, authorize?: false, tenant: walk.tenant)
    )

    assert {:ok, [_row]} = queue(reviewer, %{space: "gate"})
  end

  test "neither read has a table" do
    for resource <- [ReviewCase, CandidateOutcome],
        do: assert(Ash.Resource.Info.data_layer(resource) == Ash.DataLayer.Simple)
  end

  defp neutral(message, run_ref),
    do: message |> String.replace(run_ref, "RUN") |> String.replace(~r/bread ?crumbs.*/si, "")
end
