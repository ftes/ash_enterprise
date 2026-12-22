defmodule AshEnterprise.Mdm.WhyDemoDataTest do
  @moduledoc """
  The demo tenant's MDM why seed (`AshEnterprise.Mdm.WhyDemoData`): it runs through the
  application's own path, a second fill changes nothing, a tenant that already exists is left
  exactly as it was, and each address it hands out answers for the steward, stops at one
  `:unreadable` gap for the person without the rule-set grant, and is not found for the person
  who holds no grant at all. SYNTHETIC data only; `scripts/mdm-why-demo.sh` walks the demo
  steps over it.
  """

  use AshEnterprise.DataCase, async: false

  # The demo tenant's clinic cites documents in the evidence store.
  @moduletag evidence: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]

  require Ash.Query

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Mdm.{AttributeAssertion, MatchCandidate, MatchRuleSet}
  alias AshEnterprise.Mdm.WhyDemoData
  alias AshEnterprise.Platform.DemoTenant
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.DemoData, as: ProvenanceData

  @tables [Person, AttributeAssertion, MatchCandidate, MatchRuleSet]

  setup do
    # A tenant of its own is there first, holding a person at an address the seed also uses.
    other = tenant!(operator?: true)
    holder = member!(other, "Holds a person", [{Person, :read, :basic}])

    Person.upsert_from_source!(
      %{
        email: WhyDemoData.golden_address(),
        name: "Someone Else",
        statement_source: "gmail",
        statement_observed_at: ~U[2026-03-01 00:00:00.000000Z],
        owner_id: holder.user.id,
        owning_business_unit_id: holder.user.owning_business_unit_id
      },
      tenant: other.tenant,
      authorize?: false
    )

    %{organization: organization} = DemoTenant.run!()
    tenant = organization.id

    admin =
      User
      |> Ash.Query.filter(email == ^DemoTenant.admin_email())
      |> Ash.read_one!(authorize?: false)

    handles = WhyDemoData.populate(tenant, admin)

    %{
      other: other,
      tenant: tenant,
      admin: admin,
      handles: handles,
      steward: ProvenanceData.actor!(WhyDemoData.steward_email(), tenant),
      analyst: ProvenanceData.actor!(WhyDemoData.analyst_email(), tenant),
      outsider: ProvenanceData.actor!(WhyDemoData.outsider_email(), tenant)
    }
  end

  defp rows(tenant) do
    for resource <- @tables do
      {resource,
       resource
       |> Ash.read!(tenant: tenant, authorize?: false)
       |> Enum.map(&Map.take(&1, [:id, :updated_at]))
       |> Enum.sort_by(& &1.id)}
    end
  end

  defp addresses(handles) do
    [
      {"person", handles.golden, "name"},
      {"person", handles.golden, "email"},
      {"person", handles.merged, "name"},
      {"match_candidate", handles.candidate, "score"}
    ]
  end

  defp explain(actor, tenant, {type, id, attribute}) do
    Provenance.explain("#{Provenance.base()}/#{type}/#{id}##{attribute}",
      actor: actor,
      tenant: tenant
    )
  end

  describe "who may not read" do
    test "the person with no grant finds none of them, as a missing id is", ctx do
      for {type, id, attribute} = address <- addresses(ctx.handles) do
        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
                 explain(ctx.outsider, ctx.tenant, address)

        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
                 explain(ctx.outsider, ctx.tenant, {type, Ash.UUID.generate(), attribute})

        refute is_nil(id)
      end
    end

    test "the analyst, who holds no grant that reads the rule sets, gets one gap naming nothing",
         ctx do
      for attribute <- ["name", "email"] do
        assert {:ok, %{explanation: explanation} = result} =
                 explain(
                   ctx.analyst,
                   ctx.tenant,
                   {"person", ctx.handles.analyst_golden, attribute}
                 )

        # The one gap that says why, and the audit history's own "not recorded" ones.
        assert [%{kind: :unreadable}] = Enum.filter(explanation.gaps, &(&1.kind != :not_recorded))
        refute Enum.any?(explanation.steps, &(&1.activity =~ "survivorship:"))

        text = inspect(result)
        refute text =~ "tomas.reyes@mdm-why.example"
        refute text =~ "crm"
      end
    end

    test "nobody reads another person's golden record: the steward's is not the analyst's", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               explain(ctx.analyst, ctx.tenant, {"person", ctx.handles.golden, "name"})
    end
  end

  describe "the steward" do
    test "gets an answer for every address", ctx do
      for address <- addresses(ctx.handles) do
        assert {:ok, %{explanation: explanation}} = explain(ctx.steward, ctx.tenant, address)
        assert explanation.steps != [], "no step for #{inspect(address)}"
        assert Enum.all?(explanation.gaps, &(&1.kind != :unreadable)), inspect(explanation.gaps)
      end
    end

    test "never sees the sealed address in an answer", ctx do
      assert {:ok, result} =
               explain(ctx.steward, ctx.tenant, {"person", ctx.handles.golden, "email"})

      refute inspect(result) =~ WhyDemoData.golden_address()
    end
  end

  describe "the seed" do
    test "a second fill finds every row, returns the same handles and writes nothing", ctx do
      before = rows(ctx.tenant)
      events = Ash.count!(EventLog, authorize?: false, tenant: ctx.tenant)

      assert WhyDemoData.populate(ctx.tenant, ctx.admin) == ctx.handles
      assert rows(ctx.tenant) == before
      assert Ash.count!(EventLog, authorize?: false, tenant: ctx.tenant) == events
    end

    test "it leaves the tenant that was there first exactly as it was", ctx do
      assert [{Person, [_one]} | _] = other_rows = rows(ctx.other.tenant)

      WhyDemoData.populate(ctx.tenant, ctx.admin)

      assert rows(ctx.other.tenant) == other_rows

      [held] =
        Person |> Ash.read!(tenant: ctx.other.tenant, authorize?: false)

      assert held.name == "Someone Else"
    end

    test "the candidate it opens is in the review band, waiting for a steward", ctx do
      candidate =
        Ash.get!(MatchCandidate, ctx.handles.candidate, tenant: ctx.tenant, authorize?: false)

      assert candidate.band == :review
      assert candidate.status == :pending
    end

    test "the merge is read from what the absorbed person recorded", ctx do
      absorbed = Ash.get!(Person, ctx.handles.absorbed, tenant: ctx.tenant, authorize?: false)
      survivor = Ash.get!(Person, ctx.handles.merged, tenant: ctx.tenant, authorize?: false)

      assert absorbed.merged
      assert absorbed.master_id == survivor.id
      assert survivor.name == "Priya Nair"
      assert is_map(absorbed.merge_provenance)
    end
  end
end
