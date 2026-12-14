defmodule AshEnterprise.Attention.ProposalsTest do
  @moduledoc """
  The proposals that wait for a decision (`AshEnterprise.Attention.Proposals`): what the list
  tells nobody it should not, what it says when it cannot know, and what each place gives.
  SYNTHETIC data only.

  A broken place is really broken: its table is gone for the length of the test.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.AttentionFixtures
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]
  import ExUnit.CaptureLog

  alias AshEnterprise.Attention
  alias AshEnterprise.Attention.Proposals
  alias AshEnterprise.Bpmn.Definition, as: Process
  alias AshEnterprise.Bpmn.{HumanTask, Instance}
  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Induction.{GateOutcomes, Refutations}
  alias AshEnterprise.Mdm.{MatchCandidate, MatchRuleProposal, MatchRuleSet}
  alias AshEnterprise.SystemOne.Filter.Queryables

  alias AshEnterprise.SystemOne.{
    DmnTableProposal,
    FilterProposal,
    GateProposal,
    LawProposal,
    QuestionProposal
  }

  @golden "AshEnterprise.Canonical.Person"

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)
    admin = tenant!()

    %{
      admin: admin,
      other: tenant!(),
      nobody: member!(admin, "Nobody #{n()}", []),
      works: member!(admin, "Works #{n()}", [{HumanTask, :read, :global}]),
      reads: member!(admin, "Reads #{n()}", [{QuestionProposal, :read, :global}]),
      decides:
        member!(admin, "Decides #{n()}", [
          {QuestionProposal, :read, :global},
          {QuestionProposal, :write, :global}
        ])
    }
  end

  defp n, do: System.unique_integer([:positive])
  defp waiting(who), do: Attention.waiting_proposals!(actor: who.actor, tenant: who.tenant)
  defp standings(who), do: who |> waiting() |> Enum.map(& &1.standing) |> Enum.sort()
  defp kinds(who), do: who |> waiting() |> Enum.map(& &1.kind) |> Enum.sort()
  defp only(who, kind), do: who |> waiting() |> Enum.filter(&(&1.kind == kind))

  defp seed!(resource, who, attrs),
    do: Ash.Seed.seed!(resource, Map.put(attrs, :organization_id, who.tenant), tenant: who.tenant)

  defp question!(who, attrs \\ %{}) do
    seed!(
      QuestionProposal,
      who,
      Map.merge(
        %{
          source: "leave-policy.md",
          policy_digest: "sha256:p",
          policy_text: "SYNTHETIC secret clause",
          proposals: [%{"name" => "a"}, %{"name" => "b"}],
          profile: "synthetic",
          question_id: "synthetic",
          wire_question_hash: "sha256:w",
          raw_output: "{}"
        },
        attrs
      )
    )
  end

  defp law!(who) do
    seed!(LawProposal, who, %{
      law_id: "01",
      detector: %{"pattern" => "x"},
      detector_digest: "sha256:d",
      corpus_digest: "sha256:c",
      held_out: %{"precision" => 0.93},
      proposer: "synthetic",
      search_seed: 1
    })
  end

  defp gate!(who, base) do
    seed!(GateProposal, who, %{
      base_digest: base,
      model_digest: "sha256:m",
      xml: "<x/>",
      content_hash: "sha256:x",
      corpus_digest: "sha256:c",
      proposer: "synthetic",
      search_seed: 1
    })
  end

  defp table!(who, key, baseline) do
    seed!(DmnTableProposal, who, %{
      decision_key: key,
      name: "Risk",
      xml: "<x/>",
      content_hash: "sha256:x",
      baseline_content_hash: baseline,
      cases_digest: "sha256:c",
      proposer: "synthetic",
      search_seed: 1
    })
  end

  defp definition!(who, key, version, hash, status \\ :published) do
    seed!(Definition, who, %{
      key: key,
      name: "Risk",
      version: version,
      xml: "<x/>",
      content_hash: hash,
      status: status
    })
  end

  defp filter!(who, hash) do
    seed!(FilterProposal, who, %{
      source: "search",
      nl_text: "SYNTHETIC words somebody typed",
      nl_digest: "sha256:n",
      document: %{},
      profile: "synthetic",
      question_id: "synthetic",
      wire_question_hash: "sha256:w",
      queryables_hash: hash
    })
  end

  defp match_rules!(who, status) do
    [base, next] =
      for {version, status} <- [{n(), status}, {n(), :draft}] do
        seed!(MatchRuleSet, who, %{
          golden_resource: @golden,
          rules: [],
          survivorship: %{},
          version: version,
          status: status
        })
      end

    seed!(MatchRuleProposal, who, %{
      golden_resource: @golden,
      base_rule_set_id: base.id,
      rule_set_id: next.id,
      band_table_id: Ash.UUID.generate(),
      proposer: "synthetic",
      verdicts_digest: "sha256:v",
      replay: %{},
      changed_pairs: [%{}, %{}, %{}],
      flips: 1
    })
  end

  describe "who is told" do
    test "nothing to somebody with no grants, nor to another organization", ctx do
      for make <- [&question!/1, &law!/1, &gate!(&1, "sha256:b"), &filter!(&1, "x")],
          do: make.(ctx.admin)

      match_rules!(ctx.admin, :active)
      table!(ctx.admin, "risk", nil)
      assert length(waiting(ctx.admin)) == 6
      assert waiting(ctx.nobody) == []
      assert waiting(ctx.other) == []
    end

    test "each kind to whoever may read it, and no other", ctx do
      question!(ctx.admin)
      law!(ctx.admin)
      assert kinds(ctx.admin) == [:detector, :question]
      assert kinds(ctx.reads) == [:question]
    end

    test "who may decide, from the reader's own grants", ctx do
      question!(ctx.admin)
      assert [%{decide: :others}] = waiting(ctx.reads)
      assert [%{decide: :you}] = waiting(ctx.decides)
    end

    test "no words a person wrote that its own page keeps back", ctx do
      question!(ctx.admin)
      filter!(ctx.admin, "x")
      refute inspect(waiting(ctx.admin), limit: :infinity) =~ "SYNTHETIC"
    end

    test "the page that decides it, and none where there is none", ctx do
      question!(ctx.admin)
      law!(ctx.admin)
      assert [%{href: href}] = only(ctx.admin, :question)
      assert href == "/app/judgments/question-proposals"
      # No page decides a detector.
      assert [%{href: nil}] = only(ctx.admin, :detector)
    end

    test "a match only to a reader who may read its golden record", ctx do
      AshEnterprise.Mdm.Banding.publish_seed_bands!(ctx.admin.tenant)

      {match, _staged, _golden} =
        AshEnterprise.Mdm.TestSupport.staged_candidate!(
          ctx.admin.tenant,
          ctx.admin.user,
          "Synthetic Person",
          "synthetic@example.com"
        )

      steward = member!(ctx.admin, "Steward #{n()}", [{MatchCandidate, :read, :global}])
      assert [%{id: id, standing: :on_decision} = row] = only(ctx.admin, :match)
      assert id == "match:#{match.id}"
      assert row.title =~ "Synthetic Person"
      assert waiting(steward) == []
    end

    test "nobody without an organization is told there is nothing", ctx do
      assert [%{notice: :unread, standing: :unknown}] =
               Attention.waiting_proposals!(actor: ctx.admin.actor)
    end
  end

  describe "what it cannot know" do
    test "a place that cannot be read is a row, and the rest are still listed", ctx do
      question!(ctx.admin)
      law!(ctx.admin)
      AshEnterprise.Repo.query!("ALTER TABLE system_one_law_proposals RENAME TO law_gone")
      {rows, log} = with_log(fn -> waiting(ctx.admin) end)
      assert log =~ "could not be read"
      assert [%{notice: :unread, standing: :unknown}, %{kind: :question}] = rows
      refute inspect(rows) =~ "law"
    end

    test "a base the reader may not read is not known, never current", ctx do
      match_rules!(ctx.admin, :active)
      reader = member!(ctx.admin, "Rules #{n()}", [{MatchRuleProposal, :read, :global}])
      assert [%{standing: :current}] = waiting(ctx.admin)
      assert [%{standing: :unknown}] = waiting(reader)
    end

    test "more than the bound is said, and the oldest are the ones listed", ctx do
      start = ~U[2026-01-01 00:00:00.000000Z]

      for i <- 0..Proposals.bound(),
          do: question!(ctx.admin, %{proposed_at: DateTime.add(start, i)})

      rows = waiting(ctx.admin)
      assert [%{title: title}] = Enum.filter(rows, &(&1.notice == :more))
      assert title =~ "#{Proposals.bound()}"
      assert length(rows) == Proposals.bound() + 1
      assert hd(rows).at == start
    end
  end

  describe "out of date" do
    test "match rules learned from rules that are no longer active", ctx do
      match_rules!(ctx.admin, :retired)
      assert [%{standing: :stale, basis: basis}] = waiting(ctx.admin)
      assert basis =~ "3" and basis =~ "1"
    end

    test "a filter written for other fields", ctx do
      filter!(ctx.admin, Queryables.digest())
      filter!(ctx.admin, "sha256:older")

      assert ctx.admin |> waiting() |> Enum.map(& &1.standing) |> Enum.sort() == [
               :current,
               :stale
             ]
    end

    test "a decision table whose key has a newer definition", ctx do
      definition!(ctx.admin, "risk", 1, "sha256:one")
      table!(ctx.admin, "risk", "sha256:one")
      assert [%{standing: :current}] = waiting(ctx.admin)
      definition!(ctx.admin, "risk", 2, "sha256:two")
      assert [%{standing: :stale}] = waiting(ctx.admin)
    end

    test "not one whose key has only a newer draft, and one drafted before the first", ctx do
      definition!(ctx.admin, "risk", 1, "sha256:one")
      definition!(ctx.admin, "risk", 2, "sha256:draft", :draft)
      table!(ctx.admin, "risk", "sha256:one")
      assert [%{standing: :current}] = waiting(ctx.admin)
      table!(ctx.admin, "new", nil)
      assert [:current, nil] = standings(ctx.admin)
      definition!(ctx.admin, "new", 1, "sha256:first")
      assert [:current, :stale] = standings(ctx.admin)
    end

    test "a gate change drafted from another gate", ctx do
      {:ok, root} = GateOutcomes.root_model()
      gate!(ctx.admin, AshDecisions.Induction.Space.canonical_key(root))
      assert [%{standing: :current}] = waiting(ctx.admin)
      gate!(ctx.admin, "sha256:older")
      assert :stale in Enum.map(waiting(ctx.admin), & &1.standing)
    end
  end

  test "what the search recorded against a mined proposal is counted beside its measure", ctx do
    law!(ctx.admin)

    for ref <- ["line-1", "line-2"],
        do: Refutations.record!("laws", %{"c" => 1}, ref, tenant: ctx.admin.tenant)

    assert [%{basis: basis}] = waiting(ctx.admin)
    assert basis == "Right on 93 % of held-out examples · 2 counterexamples recorded"
  end

  describe "tasks" do
    test "an approval says how the organization approves now, and any other task does not", ctx do
      task!(ctx.works, Approval.key())
      task!(ctx.works, "some_step")
      rows = waiting(ctx.works)

      assert Enum.map(rows, &{&1.posture, &1.standing}) |> Enum.sort() ==
               [{nil, nil}, {:standard, :on_decision}]

      assert Enum.all?(rows, &(&1.kind == :task and &1.decide == :you))
      assert waiting(ctx.reads) == []
    end

    test "one about a proposal in the list is that proposal", ctx do
      question = question!(ctx.admin)
      about = %{subject_type: Atom.to_string(QuestionProposal), subject_id: question.id}
      task!(ctx.admin, "some_step", about)
      task!(ctx.works, "another_step", about)
      assert kinds(ctx.admin) == [:question]
      # Somebody who may not read the proposal still has the task.
      assert kinds(ctx.works) == [:task]
    end

    test "so is one whose process is about it, which only the process says", ctx do
      question = question!(ctx.admin)

      process =
        seed!(Process, ctx.admin, %{
          key: "synthetic",
          name: "Synthetic",
          version: 1,
          status: :published,
          xml: "<x/>",
          content_hash: "sha256:x"
        })

      run =
        seed!(Instance, ctx.admin, %{
          definition_id: process.id,
          subject_type: Atom.to_string(QuestionProposal),
          subject_id: question.id
        })

      task!(ctx.admin, "Decide", %{instance_id: run.id})
      task!(ctx.works, "Decide", %{instance_id: run.id})
      assert kinds(ctx.admin) == [:question]
      assert kinds(ctx.works) == [:task]
    end
  end

  test "the number of queries does not grow with the rows", ctx do
    fill = fn ->
      question!(ctx.admin)
      law!(ctx.admin)
      gate!(ctx.admin, "sha256:b")
      table!(ctx.admin, "risk", "sha256:one")
      filter!(ctx.admin, "x")
      match_rules!(ctx.admin, Enum.random([:retired]))
      task!(ctx.admin, Approval.key())
    end

    fill.()
    one = queries(fn -> waiting(ctx.admin) end)
    for _ <- 1..4, do: fill.()
    assert length(waiting(ctx.admin)) == 35
    assert queries(fn -> waiting(ctx.admin) end) == one
  end

  defp queries(fun) do
    me = self()
    ref = make_ref()

    :telemetry.attach(
      inspect(ref),
      [:ash_enterprise, :repo, :query],
      fn _event, _measure, _meta, _config -> send(me, ref) end,
      nil
    )

    fun.()
    :telemetry.detach(inspect(ref))
    drain(ref, 0)
  end

  defp drain(ref, count) do
    receive do
      ^ref -> drain(ref, count + 1)
    after
      0 -> count
    end
  end
end
