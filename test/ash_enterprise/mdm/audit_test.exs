defmodule AshEnterprise.Mdm.AuditTest do
  @moduledoc """
  The random audit of the match band table (AST-204, ADR 0041): a pair the table
  would merge, or keep apart, drawn at random, waits for a steward instead; the
  steward decides it without its score; the verdict is an audit sample; and the
  rules in force say what the checks found.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Mdm.TestSupport

  require Ash.Query

  alias AshEnterprise.Mdm.{Audit, ImportBatch, MatchCandidate, MatchRuleSet, StagedRecord}
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.SystemOne.HumanVerdict

  @golden "AshEnterprise.Canonical.Person"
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
    previous = Application.get_env(:ash_enterprise, Audit)
    on_exit(fn -> Application.put_env(:ash_enterprise, Audit, previous) end)

    %{organization: org, user: admin} =
      Seeder.seed_tenant(
        name: "Mdm Audit #{System.unique_integer([:positive])}",
        unique_name: "mdm-audit-#{System.unique_integer([:positive])}"
      )

    AshEnterprise.Mdm.Banding.publish_seed_bands!(Seeder.seed_platform_organization().id)
    rule_set = rule_set!(org.id, admin)

    %{org: org.id, admin: admin, rule_set: rule_set}
  end

  defp audit_everything!(band),
    do: Application.put_env(:ash_enterprise, Audit, per_10_000: [{band, 10_000}])

  defp rule_set!(org, admin) do
    MatchRuleSet
    |> Ash.Changeset.for_create(:draft, %{golden_resource: @golden, rules: @rules},
      tenant: org,
      actor: admin
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: org, actor: admin)
    |> Ash.update!()
  end

  defp golden!(org, admin, name, email) do
    AshEnterprise.Canonical.Person
    |> Ash.Changeset.for_create(:upsert_from_source, %{
      name: name,
      email: email,
      owner_id: admin.id,
      owning_business_unit_id: admin.owning_business_unit_id
    })
    |> Ash.create!(tenant: org, authorize?: false)
  end

  defp import!(org, admin, rows) do
    for {key, payload} <- rows do
      {:ok, _} = AshEnterprise.Mdm.Landing.land_row(org, "acme", payload, row_key: key)
    end

    mapping = draft_host_mapping!(org, []) |> activate_host_mapping!(org, admin)

    batch =
      ImportBatch
      |> Ash.Changeset.for_create(:open, %{mapping_id: mapping.id, source_slug: "acme"},
        tenant: org,
        actor: admin
      )
      |> Ash.create!(tenant: org, actor: admin)

    {:ok, _job} =
      %{"batch_id" => batch.id, "tenant" => org}
      |> AshEnterprise.Mdm.BatchWorker.new()
      |> Oban.insert()

    Oban.drain_queue(queue: :mdm, with_safety: false)

    [staged] =
      StagedRecord
      |> Ash.Query.filter(batch_id == ^batch.id)
      |> Ash.read!(tenant: org, authorize?: false)

    [candidate] =
      MatchCandidate
      |> Ash.Query.filter(staged_record_id == ^staged.id)
      |> Ash.read!(tenant: org, authorize?: false)

    {staged, candidate}
  end

  defp queue(org, admin) do
    MatchCandidate
    |> Ash.Query.for_read(:review_queue, %{}, tenant: org, actor: admin)
    |> Ash.Query.load([:shown_score, :audit_text])
    |> Ash.read!()
  end

  defp decide!(candidate, verdict, org, admin) do
    candidate
    |> Ash.Changeset.for_update(verdict, %{}, tenant: org, actor: admin)
    |> Ash.update!()
  end

  defp basis(decided, org) do
    HumanVerdict
    |> Ash.Query.filter(id == ^decided.human_verdict_ref["verdict_id"])
    |> Ash.read_one!(tenant: org, authorize?: false)
    |> Map.fetch!(:basis)
  end

  defp findings_text(rule_set, org) do
    rule_set |> Ash.load!(:audit_text, tenant: org, authorize?: false) |> Map.fetch!(:audit_text)
  end

  test "a pair the table would merge waits for a steward, who decides it without its score",
       %{org: org, admin: admin, rule_set: rule_set} do
    audit_everything!(:admit)
    golden!(org, admin, "Ann Existing", "ann@x.io")

    {staged, candidate} =
      import!(org, admin, [{"dupe", %{"Email" => "ann@x.io", "Full Name" => "Ann Existing"}}])

    # The table admitted it; the draw sent it to a steward instead.
    assert candidate.band == :review
    assert candidate.audit_of == :admit
    assert candidate.status == :pending
    assert Decimal.equal?(candidate.score, 1)
    assert staged.status == :review

    assert findings_text(rule_set, org) ==
             "Pairs that would have merged on their own, waiting for a check: 1."

    # In the queue, with its score hidden and a line saying why it is there.
    assert [listed] = queue(org, admin)
    assert listed.id == candidate.id
    assert listed.shown_score == nil
    assert listed.audit_text =~ "Picked at random"

    decided = decide!(candidate, :confirm, org, admin)
    assert basis(decided, org) == :audit_sample
    assert Ash.reload!(staged, authorize?: false).status == :merged

    assert findings_text(rule_set, org) ==
             "Pairs that would have merged on their own, checked by a steward: 1. " <>
               "Found to be two different records: 0 (likely 0% to 79.3% of all such pairs)."
  end

  test "a pair the table would keep apart waits for a steward too", %{
    org: org,
    admin: admin,
    rule_set: rule_set
  } do
    audit_everything!(:omit)
    golden!(org, admin, "Ann Existing", "ann@x.io")

    # The same name at another address: the name alone cannot reach the review band.
    {staged, candidate} =
      import!(org, admin, [{"other", %{"Email" => "ann@y.io", "Full Name" => "Ann Existing"}}])

    assert candidate.band == :review
    assert candidate.audit_of == :omit
    assert staged.status == :review

    decided = decide!(candidate, :reject, org, admin)
    assert basis(decided, org) == :audit_sample

    assert findings_text(rule_set, org) ==
             "Pairs that would have been kept apart, checked by a steward: 1. " <>
               "Found to be the same record: 0 (likely 0% to 79.3% of all such pairs)."
  end

  test "with nothing drawn, the table decides as before", %{org: org, admin: admin, rule_set: rs} do
    golden!(org, admin, "Ann Existing", "ann@x.io")

    {staged, candidate} =
      import!(org, admin, [{"dupe", %{"Email" => "ann@x.io", "Full Name" => "Ann Existing"}}])

    assert candidate.band == :admit
    assert candidate.audit_of == nil
    assert candidate.status == :auto_merged
    assert staged.status == :merged

    assert findings_text(rs, org) == "No pair these rules scored has been checked at random yet."
  end

  test "the draw is by id alone, the same every time, and only for a band that decided" do
    Application.put_env(:ash_enterprise, Audit, per_10_000: [admit: 500, omit: 100])
    candidates = for _ <- 1..4_000, do: %{id: Ash.UUID.generate()}

    drawn = Enum.filter(candidates, &Audit.draw?(&1, :admit))
    assert_in_delta length(drawn), 200, 45
    assert drawn == Enum.filter(candidates, &Audit.draw?(&1, :admit))
    assert_in_delta Enum.count(candidates, &Audit.draw?(&1, :omit)), 40, 20
    refute Enum.any?(candidates, &Audit.draw?(&1, :review))
  end

  test "the interval is honest about small counts" do
    assert Audit.wilson(0, 0) == {nil, nil}
    {low, high} = Audit.wilson(0, 20)
    assert low == 0.0
    assert_in_delta high, 0.161, 0.001
    {low, high} = Audit.wilson(2, 40)
    assert_in_delta low, 0.0138, 0.001
    assert_in_delta high, 0.165, 0.001
  end
end
