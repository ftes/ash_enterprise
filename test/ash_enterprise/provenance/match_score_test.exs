defmodule AshEnterprise.Provenance.MatchScoreTest do
  @moduledoc """
  Why two records matched (ADR 0078, section 4): a match candidate's `score`
  explains itself with the scoring it records, under the rule set its batch
  pinned, and each value a rule compared, named by a digest keyed under the
  golden person's erasure scope and never shown.

  The negative cases come first: a candidate the reader cannot read, a golden,
  a staged record or a rule set the reader cannot read, an erased golden (with
  and without the receipt grant), and a pair no batch scored.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Mdm.TestSupport, only: [draft_host_mapping!: 2, activate_host_mapping!: 3]
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Erasure
  alias AshEnterprise.Erasure.PersonErasure
  alias AshEnterprise.Mdm.{ImportBatch, MatchCandidate, MatchRuleSet, StagedRecord}
  alias AshEnterprise.Platform.Correlation
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Why

  @domain "match-score.synthetic.test"
  @rules [
    %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
    %{
      "name" => "name_fuzzy",
      "kind" => "fuzzy",
      "field" => "name",
      "algorithm" => "levenshtein",
      "weight" => 0.5
    }
  ]

  setup do
    Correlation.start_new()
    operator = tenant!(operator?: true)
    rule_set = rule_set!(operator)
    %{operator: operator, rule_set: rule_set}
  end

  defp grants do
    [
      {MatchCandidate, :read, :global},
      {StagedRecord, :read, :global},
      {ImportBatch, :read, :global},
      {MatchRuleSet, :read, :global},
      {Person, :read, :basic}
    ]
  end

  defp reader!(operator, grants) do
    member!(operator, "Steward #{System.unique_integer([:positive])}", grants)
  end

  defp email(label), do: "#{label}-#{System.unique_integer([:positive])}@#{@domain}"

  defp rule_set!(%{tenant: tenant, actor: actor}) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      %{golden_resource: "AshEnterprise.Canonical.Person", rules: @rules},
      tenant: tenant,
      actor: actor
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: tenant, actor: actor)
    |> Ash.update!()
  end

  # A golden person `owner` owns (Person is owner-only), with an address, so
  # it has an erasure scope to key the digests under.
  defp golden!(operator, owner, name, address) do
    Person
    |> Ash.Changeset.for_create(:upsert_from_source, %{
      name: name,
      email: address,
      owner_id: owner.user.id,
      owning_business_unit_id: owner.user.owning_business_unit_id
    })
    |> Ash.create!(tenant: operator.tenant, authorize?: false)
  end

  # A staged row in a batch opened under the active rule set, and its
  # candidate against `golden`.
  defp candidate!(operator, golden, staged_name, staged_email) do
    tenant = operator.tenant

    {:ok, source_record} =
      AshEnterprise.Mdm.Landing.land_row(
        tenant,
        "acme_contacts",
        %{"Full Name" => staged_name, "Email" => staged_email},
        row_key: "match-score-#{System.unique_integer([:positive])}"
      )

    mapping = activate_host_mapping!(draft_host_mapping!(tenant, []), tenant, operator.user)

    batch =
      ImportBatch
      |> Ash.Changeset.for_create(:open, %{mapping_id: mapping.id, source_slug: "acme_contacts"},
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!()

    staged =
      StagedRecord
      |> Ash.Changeset.for_create(
        :stage,
        %{
          batch_id: batch.id,
          source_record_id: source_record.id,
          mapped: %{"name" => staged_name, "email" => staged_email}
        },
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!()

    MatchCandidate
    |> Ash.Changeset.for_create(
      :create,
      %{
        staged_record_id: staged.id,
        golden_resource: "AshEnterprise.Canonical.Person",
        golden_id: golden.id,
        score: Decimal.new("0.83"),
        explanation: %{
          "email_exact" => %{"c" => "1", "w" => "1.0"},
          "name_fuzzy" => %{"c" => "0.67", "w" => "0.5"}
        }
      },
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!()
    |> then(&{&1, staged, batch})
  end

  defp explain(reader, candidate) do
    Provenance.explain("#{Provenance.base()}/match_candidate/#{candidate.id}#score",
      actor: reader.actor,
      tenant: reader.tenant
    )
  end

  defp explanation!(reader, candidate) do
    assert {:ok, %{explanation: explanation} = result} = explain(reader, candidate)
    {explanation, result}
  end

  defp gaps(explanation, kind), do: Enum.filter(explanation.gaps, &(&1.kind == kind))

  # Whether the reader's own read of candidates finds this one.
  defp listed?(reader, candidate) do
    MatchCandidate
    |> Ash.Query.for_read(:read, %{}, actor: reader.actor, tenant: reader.tenant)
    |> Ash.read!()
    |> Enum.any?(&(&1.id == candidate.id))
  end

  # A viewer with no grant at all.
  defp reader_without_scope!(operator), do: reader!(operator, [])

  defp golden_pair!(operator, first, second) do
    MatchCandidate
    |> Ash.Changeset.for_create(
      :create_golden_pair,
      %{
        golden_resource: "AshEnterprise.Canonical.Person",
        golden_id: first.id,
        other_golden_id: second.id,
        score: Decimal.new("0.70"),
        explanation: %{}
      },
      tenant: operator.tenant,
      authorize?: false
    )
    |> Ash.create!()
  end

  defp compared(explanation) do
    Enum.filter(
      explanation.steps,
      &(&1.relation == :used and
          match?(%AshProvenance.EntityRef{resource: "compared_value"}, &1.entity))
    )
  end

  defp scored?(explanation) do
    Enum.any?(
      explanation.steps,
      &(&1.relation == :was_generated_by and is_binary(&1.activity) and
          String.starts_with?(&1.activity, "match_candidate:"))
    )
  end

  defp erase!(operator, address) do
    assert {:ok, _receipt} =
             Erasure.erase_person(address, address, "match score test",
               actor: operator.actor,
               tenant: operator.tenant
             )
  end

  describe "what the reader may not read" do
    test "a candidate the reader cannot read is not found, like no candidate at all", %{
      operator: operator
    } do
      owner = reader!(operator, grants())
      outsider = reader!(operator, grants() -- [{MatchCandidate, :read, :global}])
      golden = golden!(operator, owner, "Ann Golden", email("ann"))
      {candidate, _staged, _batch} = candidate!(operator, golden, "Ann Staged", email("ann-s"))

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
               explain(outsider, candidate)

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
               explain(outsider, %{candidate | id: Ash.UUID.generate()})
    end

    test "a golden the reader cannot read hides the candidate: not found, like no candidate", %{
      operator: operator
    } do
      owner = reader!(operator, grants())
      # Every read of candidates, the staged rows and the batches: only the
      # golden is out of reach (Person is owner-only).
      reader = reader!(operator, grants())
      address = email("theirs")
      golden = golden!(operator, owner, "Their Golden", address)
      {candidate, _staged, _batch} = candidate!(operator, golden, "Their Staged", address)

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
               explain(reader, candidate)

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
               explain(reader, %{candidate | id: Ash.UUID.generate()})

      # No read of candidates lists it, by id or otherwise; its owner's does.
      refute listed?(reader, candidate)
      assert listed?(owner, candidate)
    end

    test "a golden pair with one golden the reader cannot read is not found", %{
      operator: operator
    } do
      owner = reader!(operator, grants())
      reader = reader!(operator, grants())

      [first, second] =
        [
          golden!(operator, reader, "Pat Mine", email("pat-mine")),
          golden!(operator, owner, "Pat Theirs", email("pat-theirs"))
        ]
        |> Enum.sort_by(& &1.id)

      candidate = golden_pair!(operator, first, second)

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
               explain(reader, candidate)

      refute listed?(reader, candidate)
      refute listed?(reader_without_scope!(operator), candidate)
    end

    test "a staged record the reader cannot read: one unreadable gap, no score", %{
      operator: operator
    } do
      reader = reader!(operator, grants() -- [{StagedRecord, :read, :global}])
      golden = golden!(operator, reader, "Bob Golden", email("bob"))
      {candidate, staged, _batch} = candidate!(operator, golden, "Bob Staged", email("bob-s"))

      {explanation, result} = explanation!(reader, candidate)

      refute scored?(explanation)
      assert compared(explanation) == []
      assert [%{summary: nil}] = gaps(explanation, :unreadable)
      refute inspect(result) =~ staged.id
      refute inspect(result) =~ "Bob Staged"
    end

    test "without a grant on the rule set: one unreadable gap, no compared value", %{
      operator: operator
    } do
      reader = reader!(operator, grants() -- [{MatchRuleSet, :read, :global}])
      golden = golden!(operator, reader, "Cy Golden", email("cy"))
      {candidate, _staged, _batch} = candidate!(operator, golden, "Cy Staged", email("cy-s"))

      {explanation, _result} = explanation!(reader, candidate)

      refute scored?(explanation)
      assert compared(explanation) == []
      assert [%{summary: nil}] = gaps(explanation, :unreadable)
    end

    test "without a grant on the batch: the same", %{operator: operator} do
      reader = reader!(operator, grants() -- [{ImportBatch, :read, :global}])
      golden = golden!(operator, reader, "Di Golden", email("di"))
      {candidate, _staged, _batch} = candidate!(operator, golden, "Di Staged", email("di-s"))

      {explanation, _result} = explanation!(reader, candidate)

      refute scored?(explanation)
      assert compared(explanation) == []
      assert [_] = gaps(explanation, :unreadable)
    end
  end

  describe "erased" do
    test "an erased golden is erased with the receipt; the staged side's values are named, unkeyed",
         %{operator: operator} do
      reader = reader!(operator, grants() ++ [{PersonErasure, :read, :global}])
      address = email("erased")
      golden = golden!(operator, reader, "Erased Golden", address)
      # A staged address of its own, so the erase leaves the staged row.
      {candidate, staged, _batch} =
        candidate!(operator, golden, "Erased Staged", email("erased-s"))

      erase!(operator, address)

      assert {:ok, _still_there} =
               StagedRecord.by_id(staged.id, tenant: operator.tenant, authorize?: false)

      receipt =
        PersonErasure
        |> Ash.Query.sort(inserted_at: :desc)
        |> Ash.read_first!(tenant: operator.tenant, authorize?: false)

      {explanation, result} = explanation!(reader, candidate)

      assert scored?(explanation)
      # The golden: one erased gap, with the receipt.
      assert [erased] = gaps(explanation, :erased)
      assert erased.receipt == "person_erasure:" <> receipt.id

      # The staged row is intact: both values it compared are named, without a
      # digest (the key went with the golden), and neither reads as erased.
      used = compared(explanation)
      assert length(used) == 2

      for step <- used do
        assert Map.new(step.entity.id)["side"] == "staged"
        assert step.entity.content_digest == nil
        assert step.summary =~ "cannot be named: its key went with the erased golden"
        refute step.summary =~ "was erased"
      end

      refute inspect(result) =~ address
      refute inspect(result) =~ "Erased Golden"
      refute inspect(result) =~ "Erased Staged"
    end

    test "without the receipt grant, erased and nothing more", %{operator: operator} do
      reader = reader!(operator, grants())
      address = email("erased-noreceipt")
      golden = golden!(operator, reader, "Gone Golden", address)
      {candidate, _staged, _batch} = candidate!(operator, golden, "Gone Staged", email("gone-s"))

      erase!(operator, address)

      {explanation, result} = explanation!(reader, candidate)

      assert [_ | _] = erased = gaps(explanation, :erased)
      assert Enum.all?(erased, &is_nil(&1.receipt))
      refute inspect(result) =~ "person_erasure:"
      refute inspect(result) =~ address
    end

    test "a staged row the erase deleted with the golden's address: one erased gap", %{
      operator: operator
    } do
      reader = reader!(operator, grants() ++ [{PersonErasure, :read, :global}])
      address = email("erased-both")
      golden = golden!(operator, reader, "Both Golden", address)
      {candidate, staged, _batch} = candidate!(operator, golden, "Both Staged", address)

      erase!(operator, address)

      assert {:error, _gone} =
               StagedRecord.by_id(staged.id, tenant: operator.tenant, authorize?: false)

      {explanation, result} = explanation!(reader, candidate)

      refute scored?(explanation)
      assert compared(explanation) == []
      assert [%{receipt: "person_erasure:" <> _}] = gaps(explanation, :erased)
      assert gaps(explanation, :unreadable) == []
      refute inspect(result) =~ address
    end
  end

  describe "a staged row beside an erased golden" do
    test "hidden from the reader, still there: unreadable, as before the erase", %{
      operator: operator
    } do
      reader =
        reader!(
          operator,
          (grants() -- [{StagedRecord, :read, :global}]) ++ [{PersonErasure, :read, :global}]
        )

      address = email("erased-hidden")
      golden = golden!(operator, reader, "Hidden Beside", address)
      {candidate, staged, _batch} = candidate!(operator, golden, "Hidden Staged", email("hid-s"))

      {before, _result} = explanation!(reader, candidate)
      assert [_] = gaps(before, :unreadable)

      erase!(operator, address)

      assert {:ok, _still_there} =
               StagedRecord.by_id(staged.id, tenant: operator.tenant, authorize?: false)

      {explanation, result} = explanation!(reader, candidate)

      refute scored?(explanation)
      assert compared(explanation) == []
      assert [%{summary: nil, receipt: nil}] = gaps(explanation, :unreadable)
      assert gaps(explanation, :erased) == []
      refute inspect(result) =~ staged.id
      refute inspect(result) =~ "person_erasure:"
    end

    test "hidden from the reader and deleted by the erase: erased, with the receipt", %{
      operator: operator
    } do
      reader =
        reader!(
          operator,
          (grants() -- [{StagedRecord, :read, :global}]) ++ [{PersonErasure, :read, :global}]
        )

      address = email("erased-hidden-gone")
      golden = golden!(operator, reader, "Gone Beside", address)
      {candidate, staged, _batch} = candidate!(operator, golden, "Gone Staged", address)

      erase!(operator, address)

      assert {:error, _gone} =
               StagedRecord.by_id(staged.id, tenant: operator.tenant, authorize?: false)

      {explanation, result} = explanation!(reader, candidate)

      refute scored?(explanation)
      assert [%{receipt: "person_erasure:" <> _}] = gaps(explanation, :erased)
      assert gaps(explanation, :unreadable) == []
      refute inspect(result) =~ address
    end
  end

  test "a pair no batch scored names no rule set and lists no compared value", %{
    operator: operator
  } do
    reader = reader!(operator, grants())

    [first, second] =
      [
        golden!(operator, reader, "Eve One", email("eve1")),
        golden!(operator, reader, "Eve Two", email("eve2"))
      ]
      |> Enum.sort_by(& &1.id)

    candidate = golden_pair!(operator, first, second)

    {explanation, _result} = explanation!(reader, candidate)

    assert scored?(explanation)
    assert compared(explanation) == []
    assert [gap] = gaps(explanation, :not_recorded)
    assert gap.summary =~ "rule set"
  end

  test "the scoring, under the batch's rule set, and each compared value by keyed digest", %{
    operator: operator,
    rule_set: rule_set
  } do
    reader = reader!(operator, grants())
    address = email("fay")
    golden = golden!(operator, reader, "Fay Golden", address)
    {candidate, staged, batch} = candidate!(operator, golden, "Fay Staged", address)

    assert batch.rule_set_id == rule_set.id

    {explanation, result} = explanation!(reader, candidate)

    assert explanation.gaps == []

    assert [scoring] =
             Enum.filter(explanation.steps, &(&1.relation == :was_generated_by))

    assert scoring.activity == "match_candidate:" <> candidate.id
    assert scoring.plan.key == "AshEnterprise.Canonical.Person"
    assert scoring.plan.version == to_string(rule_set.version)
    assert scoring.summary =~ "email_exact 1 of weight 1"

    # Both rules, on both sides: four compared values, each a keyed digest
    # under the golden's erasure scope.
    used = compared(explanation)
    assert length(used) == 4

    for step <- used do
      assert %{scope: scope, digest: digest} = step.entity.content_digest
      assert scope == golden.erasure_scope_id
      assert digest =~ ~r/\A[0-9a-f]{64}\z/
    end

    # Equal compared values show equal digests across the pair; different
    # ones do not.
    digest_of = fn side, field ->
      Enum.find_value(used, fn step ->
        id = Map.new(step.entity.id)
        if id["side"] == side and id["field"] == field, do: step.entity.content_digest.digest
      end)
    end

    assert digest_of.("staged", "email") == digest_of.("golden", "email")
    refute digest_of.("staged", "name") == digest_of.("golden", "name")

    # The rows a reader reads (the Why page and /mcp) show each digest's first
    # eight hex characters, labelled, so the equal emails read as equal; never
    # the whole digest.
    rows = Why.rows(explanation, %{})

    prefix_of = fn side, field ->
      Enum.find_value(rows, fn row ->
        from = row[:from] || ""

        if row.relation == :used and from =~ "side=#{side}" and from =~ "field=#{field}",
          do: from |> String.split("keyed digest ") |> Enum.at(1)
      end)
    end

    assert prefix_of.("staged", "email") =~ ~r/\A[0-9a-f]{8}\)\z/
    assert prefix_of.("staged", "email") == prefix_of.("golden", "email")
    refute prefix_of.("staged", "name") == prefix_of.("golden", "name")
    refute inspect(rows) =~ digest_of.("staged", "email")

    # Each compared value is derived from its record's field, as the reader reads it.
    antecedents =
      for %{relation: :was_derived_from, antecedent: %AshProvenance.Address{} = a} <-
            explanation.steps,
          do: {a.type, a.id, a.attribute}

    assert {"staged_record", staged.id, "email"} in antecedents
    assert {"person", golden.id, "email"} in antecedents

    # No compared value, and no competitor's value, is in the answer.
    for value <- [address, String.downcase(address), "Fay Golden", "fay golden", "fay staged"] do
      refute inspect(result) =~ value
    end
  end
end
