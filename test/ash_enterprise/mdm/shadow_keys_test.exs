defmodule AshEnterprise.Mdm.ShadowKeysTest do
  @moduledoc """
  Blocking keys on trial (AST-207): a row about to become a new golden record is
  looked for under wider keys; a person found goes to a steward, and the verdict
  measures the key, not the rules.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Mdm.TestSupport

  require Ash.Query

  alias AshEnterprise.Mdm.{
    ImportBatch,
    MatchCandidate,
    MatchLearning,
    MatchRuleSet,
    ShadowKeys,
    StagedRecord
  }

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
    previous = Application.get_env(:ash_enterprise, ShadowKeys)
    on_exit(fn -> Application.put_env(:ash_enterprise, ShadowKeys, previous) end)

    %{organization: org, user: admin} =
      Seeder.seed_tenant(
        name: "Mdm Shadow #{System.unique_integer([:positive])}",
        unique_name: "mdm-shadow-#{System.unique_integer([:positive])}"
      )

    AshEnterprise.Mdm.Banding.publish_seed_bands!(Seeder.seed_platform_organization().id)
    rule_set = rule_set!(org.id, admin)

    %{org: org.id, admin: admin, rule_set: rule_set}
  end

  defp check_all!, do: Application.put_env(:ash_enterprise, ShadowKeys, per_10_000: 10_000)
  defp check_none!, do: Application.put_env(:ash_enterprise, ShadowKeys, per_10_000: 0)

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

  defp decide(candidate, action, ctx) do
    candidate
    |> Ash.Changeset.for_update(action, %{}, tenant: ctx.org, actor: ctx.admin)
    |> Ash.update()
  end

  defp decide!(candidate, action, ctx) do
    {:ok, decided} = decide(candidate, action, ctx)
    decided
  end

  defp reload(candidate, ctx),
    do: Ash.get!(MatchCandidate, candidate.id, tenant: ctx.org, authorize?: false)

  defp review_status(candidate, ctx) do
    AshEnterprise.Bpmn.Instance
    |> Ash.Query.filter(subject_id == ^candidate.id)
    |> Ash.read_one!(tenant: ctx.org, authorize?: false)
    |> Map.fetch!(:status)
  end

  defp people_named(wanted, ctx) do
    AshEnterprise.Canonical.Person
    |> Ash.Query.filter(name == ^wanted)
    |> Ash.read!(tenant: ctx.org, authorize?: false)
    |> length()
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

  # "Bartholomew Li" and "B Li": far enough apart that neither the
  # address nor the name shortlist pairs them.
  defp import!(org, admin, name, address) do
    {:ok, _} =
      AshEnterprise.Mdm.Landing.land_row(
        org,
        "acme",
        %{"Full Name" => name, "Email" => address},
        row_key: "row"
      )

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

    candidates =
      MatchCandidate
      |> Ash.Query.filter(staged_record_id == ^staged.id)
      |> Ash.read!(tenant: org, authorize?: false)

    {staged, candidates}
  end

  test "a key offers its five most similar, leaving out names trigram search reaches", ctx do
    for i <- 1..30 do
      golden!(ctx.org, ctx.admin, "Bxavier#{i} Quentin Montgomery Li", "d#{i}@example.com")
    end

    reachable = golden!(ctx.org, ctx.admin, "Bo Li", "bo@example.com")
    closest = golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")

    found = ShadowKeys.find("B Li", [], ctx.org)
    ids = Enum.map(found, fn {person, _keys} -> person.id end)

    assert length(ids) == 5
    assert hd(ids) == closest.id
    refute reachable.id in ids
    assert Enum.all?(found, fn {_person, keys} -> keys == ["surname_initial"] end)
  end

  test "a person both keys find is listed under both", ctx do
    both =
      golden!(
        ctx.org,
        ctx.admin,
        "Bart Quentin Montgomery Featherstonehaugh Li",
        "bql@example.com"
      )

    assert [{found, ["first_name", "surname_initial"]}] = ShadowKeys.find("Bart Li", [], ctx.org)
    assert found.id == both.id
  end

  test "a confirm ends the row's other pairs", ctx do
    check_all!()
    AshEnterprise.Mdm.DemoData.publish_steward_review!()
    first = golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")
    golden!(ctx.org, ctx.admin, "Bernadette Oyelaran Whitcombe Li", "bern@example.com")

    {staged, [_, _] = candidates} = import!(ctx.org, ctx.admin, "B Li", "bl@example.org")
    assert Enum.all?(candidates, &(&1.status == :pending and &1.audit_of == :omit))

    right = Enum.find(candidates, &(&1.golden_id == first.id))
    [other] = candidates -- [right]

    assert %{"surname_initial" => %{waiting: 1, decided: 0}} = ShadowKeys.findings(ctx.org)

    assert review_status(right, ctx) == :running
    assert review_status(other, ctx) == :running

    decide!(right, :confirm, ctx)

    assert reload(other, ctx).status == :superseded
    assert review_status(right, ctx) == :completed
    assert review_status(other, ctx) == :cancelled
    assert Ash.get!(StagedRecord, staged.id, tenant: ctx.org, authorize?: false).status == :merged
    assert {:error, _} = decide(other, :confirm, ctx)

    assert %{"surname_initial" => %{matched: 1, decided: 1, waiting: 0}} =
             ShadowKeys.findings(ctx.org)
  end

  test "the row waits until every pair is rejected", ctx do
    check_all!()
    golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")
    golden!(ctx.org, ctx.admin, "Bernadette Oyelaran Whitcombe Li", "bern@example.com")

    {staged, [one, two]} = import!(ctx.org, ctx.admin, "B Li", "bl@example.org")

    decide!(one, :reject, ctx)

    assert Ash.get!(StagedRecord, staged.id, tenant: ctx.org, authorize?: false).status == :review
    assert people_named("B Li", ctx) == 0

    decide!(two, :reject, ctx)

    assert Ash.get!(StagedRecord, staged.id, tenant: ctx.org, authorize?: false).status ==
             :rejected

    assert people_named("B Li", ctx) == 1

    assert %{"surname_initial" => %{matched: 0, decided: 1, waiting: 0}} =
             ShadowKeys.findings(ctx.org)
  end

  test "a key's find holds the row for a steward, who does not see its score", ctx do
    check_all!()
    golden = golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")

    {staged, [candidate]} = import!(ctx.org, ctx.admin, "B Li", "bl@example.org")

    assert candidate.golden_id == golden.id
    assert candidate.shadow_keys == ["surname_initial"]
    assert candidate.status == :pending
    assert candidate.band == :review
    assert candidate.audit_of == :omit
    assert staged.status == :review

    assert [shown] =
             MatchCandidate
             |> Ash.Query.for_read(:review_queue, %{}, tenant: ctx.org, actor: ctx.admin)
             |> Ash.Query.load([:shown_score, :audit_text])
             |> Ash.read!()

    assert shown.shown_score == nil
    assert shown.audit_text

    assert %{"surname_initial" => %{waiting: 1, decided: 0}} = ShadowKeys.findings(ctx.org)
  end

  test "a confirm counts for the key and for nothing else", ctx do
    check_all!()
    golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")
    {_staged, [candidate]} = import!(ctx.org, ctx.admin, "B Li", "bl@example.org")

    decided =
      candidate
      |> Ash.Changeset.for_update(:confirm, %{}, tenant: ctx.org, actor: ctx.admin)
      |> Ash.update!()

    verdict =
      HumanVerdict
      |> Ash.Query.filter(id == ^decided.human_verdict_ref["verdict_id"])
      |> Ash.read_one!(tenant: ctx.org, authorize?: false)

    assert verdict.basis == :override

    assert %{"surname_initial" => %{matched: 1, decided: 1, waiting: 0}, "first_name" => first} =
             ShadowKeys.findings(ctx.org)

    assert first.decided == 0
    assert MatchLearning.verdicts(@golden, "", ctx.org) == []

    assert AshEnterprise.Mdm.Audit.findings(ctx.rule_set.content_hash, ctx.org).omit.decided == 0
  end

  test "a rejection leaves two people, and counts against the key", ctx do
    check_all!()
    golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")
    {staged, [candidate]} = import!(ctx.org, ctx.admin, "B Li", "bl@example.org")

    candidate
    |> Ash.Changeset.for_update(:reject, %{}, tenant: ctx.org, actor: ctx.admin)
    |> Ash.update!()

    staged = Ash.get!(StagedRecord, staged.id, tenant: ctx.org, authorize?: false)
    assert staged.status == :rejected

    assert AshEnterprise.Canonical.Person
           |> Ash.Query.filter(name in ["Bartholomew Li", "B Li"])
           |> Ash.read!(tenant: ctx.org, authorize?: false)
           |> length() == 2

    assert %{"surname_initial" => %{matched: 0, decided: 1}} = ShadowKeys.findings(ctx.org)
  end

  test "a row not drawn becomes its own golden, as before", ctx do
    check_none!()
    golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")

    {staged, []} = import!(ctx.org, ctx.admin, "B Li", "bl@example.org")

    assert staged.status == :created
  end

  test "a drawn row no key finds anyone for becomes its own golden", ctx do
    check_all!()
    golden!(ctx.org, ctx.admin, "Bartholomew Li", "bart@example.com")

    {staged, []} = import!(ctx.org, ctx.admin, "Priya Raman", "priya@example.org")

    assert staged.status == :created
  end
end
