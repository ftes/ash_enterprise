defmodule AshEnterprise.Induction.MiningTest do
  @moduledoc """
  Library learning's corpora gate (the synthesis plan §7, Mechanism 1;
  ticket 6): a prior mined from the tenant's own accepted mappings, the
  empty-corpus refusal, and the amortized search that stops early on a
  mined fit while still falling back to the exhaustive grid on a miss.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterprise.DataCase, async: true, group: :platform_tenant

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Induction.MappingOps
  alias AshEnterprise.Induction.Mining

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    %{admin: admin, tenant: admin.tenant}
  end

  test "an empty corpus is refused", %{tenant: tenant} do
    assert {:error, :corpus_empty} = Mining.load(tenant)
  end

  test "the corpus is the solution statuses only, ordered by use", %{tenant: tenant} do
    mapping!(tenant, [rule("parse_date", %{"order" => "dmy"}), rule("trim", %{})])
    mapping!(tenant, [rule("parse_date", %{"order" => "dmy"})])

    # A draft is not a solution: the default gate mines nothing from it.
    assert {:error, :corpus_empty} = Mining.load(tenant)

    assert {:ok, corpus} = Mining.load(tenant, statuses: [:draft])
    assert corpus.prior == [{"parse_date", %{"order" => "dmy"}}, {"trim", %{}}]
    assert corpus.counts[{"parse_date", %{"order" => "dmy"}}] == 2
    assert corpus.mappings == 2
    assert String.starts_with?(corpus.digest, "sha256:")
  end

  test "a mined fit ends the search early; a miss falls back to the grid" do
    corpus = %{prior: [{"parse_date", %{"order" => "dmy"}}], digest: "sha256:corpus"}

    # The corpus's operator is the recorded solution: one evaluation.
    # 07/04 as day-first is 7 April (month-first would be 4 July), and
    # 25/12 cannot be month-first at all.
    dmy = [{"07/04/2026", ~D[2026-04-07]}, {"25/12/2026", ~D[2026-12-25]}]

    assert {:ok, mined} = MappingOps.propose_field_op(dmy, mining: corpus)
    assert mined.mining == %{"hit" => true, "corpus_digest" => "sha256:corpus"}
    # The root (identity) plus the single mined candidate: two evaluations.
    assert mined.stats.evaluated == 2

    assert [%{exact?: true, rule: %{"op" => "parse_date", "args" => %{"order" => "dmy"}}} | _] =
             mined.candidates

    # A prior that cannot fit costs only itself; the exhaustive grid still
    # answers, and the lineage says the prior missed.
    spaced = [{"  Zoe  ", "Zoe"}, {"  Data  ", "Data"}]

    assert {:ok, missed} = MappingOps.propose_field_op(spaced, mining: corpus)
    assert missed.mining["hit"] == false
    assert missed.mining["corpus_digest"] == "sha256:corpus"
    assert [%{exact?: true, rule: %{"op" => op}} | _] = missed.candidates
    assert op in ["trim", "collapse_whitespace", "identity"]
    assert missed.stats.evaluated > 1
  end

  defp mapping!(tenant, field_rules) do
    AshEnterprise.Mdm.Mapping
    |> Ash.Changeset.for_create(:draft, %{
      direction: :ingress,
      source: "manual_csv",
      stream: "mining_test_#{System.unique_integer([:positive])}",
      target_resource: "AshEnterprise.Canonical.Person",
      field_rules: field_rules,
      observed_schema: %{"Email" => %{}}
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp rule(op, args), do: %{"path" => "Email", "target" => "email", "op" => op, "args" => args}
end
