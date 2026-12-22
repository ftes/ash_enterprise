defmodule AshEnterprise.Provenance.JudgedFactTest do
  @moduledoc """
  A judged fact explains itself (ADR 0078, section 4): the banding that admitted
  it, the DMN evaluation and the rules it matched, the observations the band
  table read, the atoms those cited, and past each atom the parse run that cut it
  and the document version that run read — every record read as the reader, so
  a record the reader may not read is an `:unreadable` gap that names nothing.
  """

  use AshEnterprise.DataCase, async: false

  @moduletag evidence: true

  import AshEnterprise.SystemOne.Support, only: [record!: 1]
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]

  require Ash.Query

  alias AshEnterprise.Decisions.Evaluation
  alias AshEnterprise.Platform.Correlation
  alias AshEnterprise.Provenance
  alias AshEnterprise.Repo
  alias AshEnterprise.SystemOne.{Banding, Fact, Judgment}
  alias AshEnterprise.Test.JudgedFacts
  alias AshEnterprise.Test.Quality.BandTables
  alias AshJudgments.Facts.Materialiser

  @grants [{Fact, :read, :global}, {Banding, :read, :global}, {Evaluation, :read, :global}] ++
            [{Judgment, :read, :global}]

  # The band table every fact here is banded through is certified, unless a
  # test is tagged `certified: false`.
  setup ctx do
    Correlation.start_new()
    operator = tenant!(operator?: true)
    definition = BandTables.published!()

    if Map.get(ctx, :certified, true) do
      BandTables.certify!(definition, %{
        definition_version: "1",
        content_hash: JudgedFacts.content_hash()
      })
    end

    %{operator: operator, definition: definition}
  end

  # One admitted fact with the whole chain behind it, its band table certified.
  # `evaluation` overrides what the recorded evaluation says.
  defp judged_fact!(ctx, evaluation \\ %{}),
    do: JudgedFacts.judged_fact!(ctx.definition, ctx.operator.tenant, evaluation: evaluation)

  defp reader!(ctx, grants \\ @grants),
    do: member!(ctx.operator, "Judged reader #{System.unique_integer([:positive])}", grants)

  defp explain(reader, fact) do
    {:ok, %{explanation: explanation}} =
      Provenance.explain("#{Provenance.base()}/fact/#{fact.id}#value",
        actor: reader.actor,
        tenant: reader.tenant
      )

    explanation
  end

  # The chain's own steps of one relation, leaving out the evidence walk past
  # the atoms (whose steps all name a parse run): `walk/1` has those.
  defp relations(explanation, relation),
    do: Enum.filter(explanation.steps, &(&1.relation == relation and not walk?(&1)))

  defp walk(explanation), do: Enum.filter(explanation.steps, &walk?/1)

  defp walk?(step), do: String.starts_with?(step.activity || "", "parse_run:")

  defp kinds(explanation), do: Enum.map(explanation.gaps, & &1.kind)

  test "the chain runs from the fact through the matched rule to the atoms", ctx do
    chain = judged_fact!(ctx)
    explanation = explain(reader!(ctx), chain.fact)

    assert [generated] = relations(explanation, :was_generated_by)
    assert generated.entity.type == "fact"
    assert generated.activity =~ "banding:#{chain.banding.id}"

    assert [used] = relations(explanation, :used)
    assert used.summary =~ "rule_imperative"

    atom_steps =
      explanation
      |> relations(:was_derived_from)
      |> Enum.filter(&(&1.antecedent.type == "addressed_atom"))

    assert Enum.sort(Enum.map(atom_steps, & &1.antecedent.id)) ==
             Enum.sort(chain.document.atom_ids)

    assert explanation.gaps == []
    refute inspect(explanation) =~ "Fix the bug"
  end

  test "past each atom, the parse run that cut it and the document version it read", ctx do
    chain = judged_fact!(ctx)
    explanation = explain(reader!(ctx), chain.fact)
    run = "parse_run:" <> chain.document.parse_run_id

    generated = Enum.filter(walk(explanation), &(&1.relation == :was_generated_by))
    assert Enum.sort(Enum.map(generated, & &1.entity.id)) == Enum.sort(chain.document.atom_ids)
    assert Enum.all?(generated, &(&1.activity == run))

    assert [%{agent_label: "test-ingester"} = instrument] =
             Enum.filter(walk(explanation), &(&1.relation == :was_associated_with))

    assert instrument.summary == "parse run #{chain.document.parse_run_id}, ok"

    assert [used] = Enum.filter(walk(explanation), &(&1.relation == :used))
    assert used.entity.type == "document_version"
    assert used.entity.id == chain.document.version_id
    assert used.summary =~ chain.document.sha256

    assert explanation.gaps == []
  end

  test "a document version gone behind its run is an erased gap of the run", ctx do
    chain = judged_fact!(ctx)
    JudgedFacts.orphan_document_version!(chain.document.version_id)

    explanation = explain(reader!(ctx), chain.fact)

    assert [gap] = explanation.gaps
    assert gap.kind == :erased
    assert gap.of.type == "parse_run"
    assert gap.of.id == chain.document.parse_run_id
    assert gap.summary == "the document version this run read is gone"
    assert Enum.filter(walk(explanation), &(&1.relation == :used)) == []
  end

  test "the band table's certification and each judgment's instrument are named", ctx do
    chain = judged_fact!(ctx)
    explanation = explain(reader!(ctx), chain.fact)

    assert [certified] = relations(explanation, :was_attributed_to)
    assert certified.entity.type == "band_table_certification"
    assert certified.summary =~ "band table certified"

    assert [instrument] = relations(explanation, :was_associated_with)
    assert instrument.activity == "judgment_observation:#{chain.observation.id}"
    assert instrument.summary =~ "answered by"
  end

  @tag certified: false
  test "a band table nobody certified, and a judgment that cites no atoms, are gaps", ctx do
    chain = JudgedFacts.judged_fact!(ctx.definition, ctx.operator.tenant, atoms?: false)
    explanation = explain(reader!(ctx), chain.fact)

    assert relations(explanation, :was_attributed_to) == []

    assert Enum.sort(Enum.map(explanation.gaps, &{&1.kind, &1.summary})) == [
             {:not_recorded,
              "no certification is recorded for band table #{ctx.definition.key} version 1"},
             {:not_recorded, "no evidence recorded: the judgment cites no atoms"}
           ]
  end

  test "an evaluation that matched no rule is an answer, one that failed is a gap", ctx do
    none = judged_fact!(ctx, %{matched_rule_ids: [], hit_policy: "UNIQUE"})
    explanation = explain(reader!(ctx), none.fact)

    assert [%{summary: "no rule matched" <> _}] = relations(explanation, :used)
    assert explanation.gaps == []

    failed =
      judged_fact!(ctx, %{
        matched_rule_ids: [],
        hit_policy: "UNIQUE",
        error: %{"message" => "secret detail"}
      })

    explanation = explain(reader!(ctx), failed.fact)

    assert kinds(explanation) == [:failed]
    refute inspect(explanation) =~ "secret detail"

    unrecorded = judged_fact!(ctx, %{matched_rule_ids: [], hit_policy: nil})
    explanation = explain(reader!(ctx), unrecorded.fact)

    assert kinds(explanation) == [:not_recorded]
  end

  test "an atom that was shredded is erased, and says nothing else of it", ctx do
    chain = judged_fact!(ctx)
    assert :ok = AshEvidence.Domain.destroy_document_version(chain.document.version_id)

    explanation = explain(reader!(ctx), chain.fact)

    assert kinds(explanation) == [:erased, :erased]

    assert [] ==
             explanation
             |> relations(:was_derived_from)
             |> Enum.filter(&(&1.antecedent.type == "addressed_atom"))

    assert [%{relation: :used}] = relations(explanation, :used)
  end

  describe "what the reader may not read is a gap that names nothing" do
    test "without the banding grant the chain stops at the fact", ctx do
      chain = judged_fact!(ctx)

      explanation =
        explain(reader!(ctx, List.delete(@grants, {Banding, :read, :global})), chain.fact)

      assert :unreadable in kinds(explanation)
      assert relations(explanation, :used) == []
      refute inspect(explanation) =~ chain.banding.id
      refute inspect(explanation) =~ chain.evaluation.id
    end

    test "without the evaluation grant the observations still answer", ctx do
      chain = judged_fact!(ctx)

      explanation =
        explain(reader!(ctx, List.delete(@grants, {Evaluation, :read, :global})), chain.fact)

      assert kinds(explanation) == [:unreadable]
      assert relations(explanation, :used) == []
      assert [_, _, _] = relations(explanation, :was_derived_from)
      refute inspect(explanation) =~ chain.evaluation.id
    end

    test "without the ledger grant no observation or atom is named", ctx do
      chain = judged_fact!(ctx)

      explanation =
        explain(reader!(ctx, List.delete(@grants, {Judgment, :read, :global})), chain.fact)

      assert :unreadable in kinds(explanation)
      assert relations(explanation, :was_derived_from) == []
      refute inspect(explanation) =~ chain.observation.id
      assert Enum.all?(chain.document.atom_ids, &(not (inspect(explanation) =~ &1)))
    end

    test "an observation the reader may not read beside one it may is unreadable, not missing",
         ctx do
      chain = judged_fact!(ctx)

      # A second observation the banding names, in another tenant: the reader's
      # read of the ledger never returns it, as it would not return a row its
      # grants withheld.
      elsewhere = tenant!(operator?: true)
      hidden = record!(tenant: elsewhere.tenant, atom_ids: [])

      Repo.query!(
        "UPDATE system_one_bandings SET observation_ids = observation_ids || $1::uuid[] WHERE id = $2::uuid",
        [[Ecto.UUID.dump!(hidden.id)], Ecto.UUID.dump!(chain.banding.id)]
      )

      explanation = explain(reader!(ctx), chain.fact)

      # The readable observation and its atoms still answer.
      assert [_, _, _] = relations(explanation, :was_derived_from)

      # The hidden one is one gap that names nothing, and it is not "not recorded".
      assert kinds(explanation) == [:unreadable]
      assert [%{summary: nil, receipt: nil, at: nil}] = explanation.gaps
      refute inspect(explanation) =~ hidden.id
    end

    test "a reader who cannot read the fact is told it is not found", ctx do
      chain = judged_fact!(ctx)
      reader = reader!(ctx, [])

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
               Provenance.explain("#{Provenance.base()}/fact/#{chain.fact.id}#value",
                 actor: reader.actor,
                 tenant: reader.tenant
               )
    end
  end

  describe "a fact with no recorded admission" do
    test "is not recorded, not guessed, when its scope names the reader's organization", ctx do
      fact = unadmitted_fact!(%{"organization" => ctx.operator.tenant})
      explanation = explain(reader!(ctx), fact)

      assert :not_recorded in kinds(explanation)
      assert relations(explanation, :used) == []
    end

    # The facts table carries no tenant: one that nothing ties to the reader's may be
    # anybody's (`AshEnterprise.Provenance.Tenancy`).
    test "is not found when nothing says whose it is, or it is another's", ctx do
      reader = reader!(ctx)

      for scope <- [nil, %{"organization" => Ash.UUID.generate()}, %{"site" => "north"}] do
        fact = unadmitted_fact!(scope)

        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
                 Provenance.explain("#{Provenance.base()}/fact/#{fact.id}#value",
                   actor: reader.actor,
                   tenant: reader.tenant
                 )
      end
    end
  end

  defp unadmitted_fact!(scope) do
    subject_id = "replayed-#{System.unique_integer([:positive])}"

    assert {:ok, :materialised} =
             Materialiser.materialise(%{
               result: :admitted,
               subject: %{"type" => "commit", "id" => subject_id},
               predicate: "commit_message_imperative",
               value: "imperative",
               holds: true,
               grade: :grant,
               scope: scope,
               admission_id: nil,
               effective_at: ~U[2026-06-01 12:00:00Z]
             })

    [fact] = Fact |> Ash.Query.filter(subject_id == ^subject_id) |> Ash.read!(authorize?: false)
    fact
  end
end
