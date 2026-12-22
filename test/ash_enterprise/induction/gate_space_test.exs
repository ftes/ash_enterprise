defmodule AshEnterprise.Induction.GateSpaceTest do
  @moduledoc """
  The gate-question Space (the synthesis plan's S3, second half): the
  corpus records settled tool calls, the Gate 0 split draws on sessions,
  and a planted gate behavior is recovered as a top-of-table rule over the
  seed table's own feature columns — without disturbing what the seed
  already refuses.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshAgentTools.Laws.Induction
  alias AshDecisions.Induction
  alias AshEnterprise.Induction.{GateOutcomes, GateSnapshot, GateSpace, Research}

  alias AshEnterprise.SystemOne.GateProposal
  alias AshJudgments.Calibration.Splits
  alias Boxic.DMN

  @decision "Gate"

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  test "records outcomes, splits by session, and builds engine-computed cases", %{
    tenant: tenant
  } do
    {:ok, root} = GateOutcomes.root_model()
    rows = seed_corpus(tenant)
    splits = GateOutcomes.split_sessions(rows)

    # The split is a deterministic function of the session: the same call
    # twice assigns the same side, and the test's two sessions really sit
    # on opposite sides.
    assert splits == GateOutcomes.split_sessions(rows)
    assert MapSet.size(MapSet.new(Map.values(splits))) == 2

    cases = GateOutcomes.cases(rows, root)

    assert Enum.all?(cases, fn case ->
             optimise? =
               GateOutcomes.split_sessions(rows)[case.session_ref] == :optimise

             optimise? and is_map(case.expected) and is_binary(case.expected["decision"])
           end)

    # Every case carries the table's own feature values, computed by the
    # FEEL engine — the boolean `matches/2` columns included.
    table = AshDecisions.Induction.Space.table(root, @decision)

    assert Enum.all?(cases, fn case ->
             Enum.all?(table.inputs, fn clause ->
               Map.has_key?(case.inputs, clause.expression)
             end)
           end)

    # The digest is stable and content-derived.
    assert GateOutcomes.corpus_digest(rows) == GateOutcomes.corpus_digest(rows)
    assert "sha256:" <> _ = GateOutcomes.corpus_digest(rows)
  end

  test "recovers a planted gate behavior without disturbing the table's own denies", %{
    tenant: tenant
  } do
    {:ok, root} = GateOutcomes.root_model()
    rows = seed_corpus(tenant)

    cases = GateOutcomes.cases(rows, root)
    assert cases != [], "the optimise side carries the planted approvals"

    {:ok, result} =
      Research.run!(
        GateSpace,
        [Induction.Proposers],
        Induction.Scorer,
        cases,
        Keyword.merge(
          [
            space: "gate",
            run_ref: "gate-test-#{System.unique_integer([:positive])}",
            seed: 13,
            max_generations: 4,
            cases_digest: GateOutcomes.corpus_digest(cases),
            tenant: tenant,
            context: %{
              decision: @decision,
              model: root,
              baseline_rule_count: AshDecisions.Induction.Space.rule_count(root, @decision),
              allowed_values: GateOutcomes.allowed_values(),
              proposals_per_generation: 8
            }
          ],
          GateSnapshot.opts()
        )
      )

    # The search proposed something better than its own root, and the
    # winner generalizes the way the feature columns say: plain commands
    # the corpus approved are allowed, while what the seed refuses — the
    # force push — stays refused.
    winner = Enum.find(result.candidates, &(&1.proposer != :root))
    assert winner != nil, "the search found no candidate better than the seed table"

    model = winner.candidate

    # The recovered rule allows exactly the approved shape: plain commands
    # whose features the table computes false. A mix command is a different
    # vector — the winner leaves it to the table's own rules, and the table
    # refuses phx.server.
    assert GateOutcomes.decision(model, plain("ls -la")) == "allow"
    assert GateOutcomes.decision(model, plain("grep -r foo .")) == "allow"
    assert GateOutcomes.decision(model, plain("cat README.md")) == "allow"
    assert GateOutcomes.decision(model, plain("mix phx.server")) == "deny"

    # Held out: the refused session sits on the calibration side, and the
    # winner earns its measure there.
    held_out = GateOutcomes.held_out_measure(model, rows)
    assert held_out.n > 0
    assert held_out.precision >= GateOutcomes.precision_bar()
  end

  test "a proposal files, refuses broken XML, renders the landing, and is person-gated", %{
    admin: admin,
    tenant: tenant
  } do
    {:ok, root} = GateOutcomes.root_model()
    rows = seed_corpus(tenant)
    cases = GateOutcomes.cases(rows, root)

    {:ok, result} =
      Research.run!(
        GateSpace,
        [Induction.Proposers],
        Induction.Scorer,
        cases,
        Keyword.merge(
          [
            space: "gate",
            run_ref: "gate-propose-#{System.unique_integer([:positive])}",
            seed: 13,
            max_generations: 4,
            cases_digest: GateOutcomes.corpus_digest(cases),
            tenant: tenant,
            context: %{
              decision: @decision,
              model: root,
              baseline_rule_count: AshDecisions.Induction.Space.rule_count(root, @decision),
              allowed_values: GateOutcomes.allowed_values(),
              proposals_per_generation: 8
            }
          ],
          GateSnapshot.opts()
        )
      )

    winner = Enum.find(result.candidates, &(&1.proposer != :root))
    {:ok, xml} = DMN.encode_xml(winner.candidate)

    file_propose = fn xml ->
      Ash.create(
        Ash.Changeset.for_create(GateProposal, :propose, %{
          base_digest: AshDecisions.Induction.Space.canonical_key(root),
          xml: xml,
          corpus_digest: GateOutcomes.corpus_digest(rows),
          held_out: %{"precision" => 1.0, "false_allows" => 0, "false_denies" => 0, "n" => 4},
          proposer: "AshInduction.Search 0.1.0",
          search_seed: 13,
          search_stats: %{},
          scores: %{}
        }),
        tenant: tenant,
        authorize?: false
      )
    end

    assert {:ok, proposal} = file_propose.(xml)
    assert proposal.status == :proposed
    assert "sha256:" <> _ = proposal.content_hash
    assert "sha256:" <> _ = proposal.model_digest

    # What was reviewed is what would land: the bytes and the file path.
    assert %{"file" => "priv/decisions/agent_gate_rules.dmn", "xml" => ^xml} =
             GateProposal.to_xml(proposal)

    assert {:error, _errors} = file_propose.("<definitions><broken/>")

    # Confirm is a person's act (the same ADR 0079 lifecycle
    # LawProposalTest covers: a system actor is refused by the person
    # gate before any bypass).
    {:ok, confirmed} =
      Ash.Changeset.for_update(proposal, :confirm, %{}, tenant: tenant, actor: admin.actor)
      |> Ash.update()

    assert confirmed.status == :confirmed
    assert confirmed.confirmed_by =~ "@"
  end

  # -- fixtures --

  defp seed_corpus(tenant) do
    {approved_session, refused_session} = opposite_sessions()

    approved =
      for command <- ["ls -la", "grep -r foo .", "cat README.md"] do
        %{
          tool: "bash",
          command_input: command,
          path: "",
          repo_kind: "first_party",
          session_ref: approved_session,
          table_decision: "defer",
          rule_id: nil,
          settled: :approved
        }
      end

    refused = [
      %{
        tool: "bash",
        command_input: "mix phx.server",
        path: "",
        repo_kind: "first_party",
        session_ref: refused_session,
        table_decision: "deny",
        rule_id: "ae_phx_server",
        settled: :refused
      }
    ]

    Enum.each(approved ++ refused, &GateOutcomes.record_outcome!(&1, tenant: tenant))
    GateOutcomes.corpus(tenant: tenant)
  end

  # The split is deterministic, so the fixture picks its session names
  # deterministically: the approved calls must sit on the optimise side
  # (that is what the walk mines), the refusal on the other side — then
  # the held-out measure asks the winner about the refusal.
  defp opposite_sessions do
    approved =
      Enum.find(1..50, fn n -> split_of("sleep-fixture-#{n}") == :optimise end) ||
        raise "no optimise-side session"

    approved_side = split_of("sleep-fixture-#{approved}")

    refused =
      Enum.find(1..50, fn n ->
        session = "sleep-fixture-#{n}"
        session != "sleep-fixture-#{approved}" and split_of(session) != approved_side
      end) || raise "no calibration-side session"

    {"sleep-fixture-#{approved}", "sleep-fixture-#{refused}"}
  end

  defp split_of(session) do
    Splits.assign_split(session,
      salt: "gate_outcomes",
      weights: [optimise: 60, calibration: 40, test: 0]
    )
  end

  defp plain(command) do
    %{"tool" => "bash", "command" => command, "path" => "", "repo_kind" => "first_party"}
  end
end
