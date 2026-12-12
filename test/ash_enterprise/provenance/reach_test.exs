defmodule AshEnterprise.Provenance.ReachTest do
  @moduledoc """
  What an address can reach (ADR 0078, the 2026-12-12 amendment). Every resource of the
  model is either addressable or left out with a reason, and an address opens nothing
  its reader could not open another way: not a record behind a door that is closed to
  them, not another tenant's, not a value the model marks sensitive, however it was
  derived. An explainer that breaks is said to have failed.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  @moduletag evidence: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1, member!: 3]
  import ExUnit.CaptureLog

  alias Ash.Resource.Info
  alias AshEnterprise.Accounts.Team
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.{Registry, Walk}
  alias AshEnterprise.Provenance.Registry.Declaration
  alias AshEnterprise.SystemOne.{Banding, Fact}
  alias AshEnterprise.Test.JudgedFacts
  alias AshEnterprise.Test.Provenance.{Broken, Thing, UncheckedRegistry}
  alias AshEnterprise.Test.Provenance.Registry, as: TestRegistry
  alias AshEnterprise.Test.Quality.BandTables

  defp explain(person, iri),
    do: Provenance.explain(iri, actor: person.actor, tenant: person.tenant)

  defp address(type, id, field), do: "#{Provenance.base()}/#{type}/#{id}##{field}"

  defp not_found?({:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}}), do: true
  defp not_found?({:error, %Ash.Error.Query.NotFound{}}), do: true
  defp not_found?(_answer), do: false

  describe "the declaration" do
    test "every inventoried resource is addressable or left out with a reason" do
      inventoried =
        Enum.map(AshOntology.Overlay.resources(), &AshOntology.Overlay.resource!(&1.module))

      registered = Registry.resources()
      left_out = Enum.flat_map(Registry.left_out(), &elem(&1, 1))

      assert inventoried -- (registered ++ left_out) == []
      assert Enum.all?(Registry.left_out(), fn {reason, _} -> String.length(reason) > 20 end)
    end

    test "a registered resource has a public primary read that needs nothing but an id" do
      for resource <- Registry.resources() do
        read = Info.primary_action(resource, :read)

        assert read && read.public?, "#{inspect(resource)} has no public primary read"

        assert [] == Enum.filter(read.arguments, &(not &1.allow_nil? and is_nil(&1.default))),
               "#{inspect(resource)}'s primary read needs an argument"
      end
    end

    test "a registered resource has row policies of its own, or is a facade over one that has" do
      for resource <- Registry.resources() do
        row_source = AshStrangler.Facade.Info.source(resource) || resource

        assert Ash.Policy.Authorizer in Info.authorizers(row_source),
               "#{inspect(resource)} has no row policies"
      end
    end

    test "a registered resource is scoped to a tenant, or says why it is not" do
      for resource <- Registry.resources() do
        assert Registry.tenancy(resource) in [:tenant, :shared, :operator, :proved],
               "#{inspect(resource)} is in no tenant and the registry does not say why"
      end
    end

    test "an address holds an id and no personal value" do
      for resource <- Registry.resources() do
        assert [key] = Info.primary_key(resource)
        attribute = Info.attribute(resource, key)

        refute attribute.sensitive?
        assert attribute.type in [Ash.Type.UUID, Ash.Type.UUIDv7], inspect(resource)
      end
    end

    test "a resource with no row policies, whose door is all there is, has no address" do
      for resource <- [
            AshCompliance.Resources.Finding,
            AshCompliance.Resources.ComplianceEvaluation,
            AshCompliance.Resources.PolicyBundle,
            AshCompliance.Resources.EvidenceArtifact
          ] do
        assert :error = Registry.token(resource)
        assert resource in Enum.flat_map(Registry.left_out(), &elem(&1, 1))
      end
    end

    test "a token collision, and a resource declared twice, are refused" do
      assert_raise ArgumentError,
                   ~r/two resources are registered under one type token: run/,
                   fn ->
                     Declaration.check!([{"run", Team}, {"run", Person}], [])
                   end

      assert_raise ArgumentError, ~r/registered under two type tokens/, fn ->
        Declaration.check!([{"team", Team}, {"crew", Team}], [])
      end

      assert_raise ArgumentError, ~r/registered and left out: .*Team/, fn ->
        Declaration.check!([{"team", Team}], [{"a reason", [Team]}])
      end

      assert_raise ArgumentError, ~r/not a lowercase identifier/, fn ->
        Declaration.check!([{"Team/1", Team}], [])
      end
    end

    test "a registry that collides does not compile" do
      code = """
      defmodule AshEnterprise.Provenance.ReachTest.Colliding do
        AshEnterprise.Provenance.Registry.Declaration.check!(
          [{"run", AshEnterprise.Execution.Run}, {"run", AshEnterprise.Lineage.Run}], [])
      end
      """

      assert_raise ArgumentError, ~r/one type token/, fn -> Code.compile_string(code) end
    end
  end

  describe "a record in front of which there is only a door" do
    setup do
      %{admin: tenant!(), finding: Ash.UUID.generate()}
    end

    # Registered by mistake: the walk still asks the door, and still asks for a tenancy
    # rule, so the declaration is not the only thing in the way.
    test "stays shut to someone the door refuses", %{admin: admin, finding: finding} do
      member = member!(admin, "No compliance grant", [{Team, :read, :global}])

      refute AshEnterprise.Surfaces.shown_to?(AshCompliance.Resources.Finding, member.actor)

      assert not_found?(
               Walk.explain(address("finding", finding, "status"),
                 actor: member.actor,
                 tenant: member.tenant,
                 registry: UncheckedRegistry
               )
             )
    end

    test "the check reads the reader's context and never queries", %{admin: admin} do
      {:ok, queries} = Agent.start_link(fn -> 0 end)
      test_pid = self()

      :telemetry.attach(
        "reach-queries",
        [:ash_enterprise, :repo, :query],
        fn _event, _measured, _meta, _config ->
          if self() == test_pid, do: Agent.update(queries, &(&1 + 1))
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach("reach-queries") end)

      for resource <- [
            AshCompliance.Resources.Finding,
            AshEnterprise.Audit.EventLog,
            AshEnterprise.Lineage.Run,
            Team
          ],
          do: AshEnterprise.Surfaces.shown_to?(resource, admin.actor)

      assert Agent.get(queries, & &1) == 0

      # The counter counts.
      Ash.count!(Team, actor: admin.actor, tenant: admin.tenant)
      assert Agent.get(queries, & &1) > 0
    end

    test "a record behind a door opens for someone it admits", %{admin: admin} do
      auditor =
        member!(admin, "Auditor", [{AshEnterprise.Audit.EventLog, :read, :global}])

      other = member!(admin, "No audit grant", [{Team, :read, :global}])

      assert AshEnterprise.Surfaces.shown_to?(AshEnterprise.Audit.EventLog, auditor.actor)
      refute AshEnterprise.Surfaces.shown_to?(AshEnterprise.Audit.EventLog, other.actor)
    end
  end

  describe "another tenant's record" do
    test "reads as one that does not exist" do
      here = tenant!()
      elsewhere = tenant!()
      reader = member!(here, "Reader", [{Team, :read, :global}])

      [team] =
        AshEnterprise.Test.DailyFixtures.teams!(elsewhere, 1) |> List.wrap() |> teams(elsewhere)

      [own] = AshEnterprise.Test.DailyFixtures.teams!(here, 1) |> List.wrap() |> teams(here)

      assert {:ok, _answer} = explain(reader, address("team", own.id, "name"))

      theirs = explain(reader, address("team", team.id, "name"))
      absent_id = Ash.UUID.generate()
      absent = explain(reader, address("team", absent_id, "name"))

      assert not_found?(theirs)

      # All but the id that was asked about, and the line of this test.
      said = fn {:error, %{errors: [error]}} ->
        Map.drop(error, [:primary_key, :stacktrace])
      end

      assert said.(theirs) == said.(absent)
    end

    test "a fact, which carries no tenant, is found only where it was admitted" do
      admin = tenant!(operator?: true)
      elsewhere = tenant!(operator?: true)
      chain = JudgedFacts.judged_fact!(BandTables.published!(), elsewhere.tenant)

      grants = [{Fact, :read, :global}, {Banding, :read, :global}]
      outsider = member!(admin, "Reads every fact", grants)
      insider = member!(elsewhere, "Reads every fact", grants)

      assert {:ok, _answer} = explain(insider, address("fact", chain.fact.id, "value"))
      assert not_found?(explain(outsider, address("fact", chain.fact.id, "value")))
    end
  end

  describe "a value the model marks sensitive" do
    setup do
      thing =
        Thing
        |> Ash.Changeset.for_create(:create, %{a: "shown", quiet: "SYNTHETIC-SECRET"},
          authorize?: false
        )
        |> Ash.create!()

      %{thing: thing}
    end

    for field <- ~w(quiet over_quiet over_over_quiet opaque_quiet) do
      test "is nowhere in the answer about #{field}", %{thing: thing} do
        {:ok, answer} =
          Walk.explain(address("test_thing", thing.id, unquote(field)),
            actor: nil,
            registry: TestRegistry
          )

        refute inspect(answer, limit: :infinity, printable_limit: :infinity) =~ "SYNTHETIC-SECRET"
      end
    end

    test "a calculation that reads none of it still shows its value", %{thing: thing} do
      {:ok, %{explanation: explanation}} =
        Walk.explain(address("test_thing", thing.id, "d1"), actor: nil, registry: TestRegistry)

      assert Enum.any?(explanation.steps, &(&1.value == {:value, "shown"}))
    end
  end

  describe "an explainer that breaks" do
    setup do
      thing =
        Thing
        |> Ash.Changeset.for_create(:create, %{a: "SYNTHETIC-VALUE"}, authorize?: false)
        |> Ash.create!()

      %{thing: thing}
    end

    for how <- ~w(raises throws errors malformed)a do
      test "is a failed gap when it #{how}, and the next is still asked", %{thing: thing} do
        Process.put(Broken, unquote(how))

        {answer, log} =
          with_log(fn ->
            Walk.explain(address("test_thing", thing.id, "a"),
              actor: nil,
              registry: Broken
            )
          end)

        assert {:ok, %{explanation: explanation}} = answer
        assert :failed in Enum.map(explanation.gaps, & &1.kind)
        # RecordColumns, or its own gap, came after it.
        assert length(explanation.gaps) + length(explanation.steps) > 1
        # The log says what broke and nothing of what it was about.
        assert log =~ "Broken"
        refute log =~ "SYNTHETIC-VALUE"
      end
    end
  end

  defp teams(_created, tenant),
    do:
      Team
      |> Ash.Query.sort(:name)
      |> Ash.read!(tenant: tenant.tenant, authorize?: false)
      |> Enum.filter(&String.starts_with?(&1.name, "Team"))
end
