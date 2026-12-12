defmodule AshEnterprise.Provenance.GoldenValueTest.FailingDomain do
  @moduledoc "The test domain for a source whose read errors."

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshEnterprise.Provenance.GoldenValueTest.FailingSource
  end
end

defmodule AshEnterprise.Provenance.GoldenValueTest.FailingSource do
  @moduledoc "A source object whose every read fails, as a broken store would."

  use Ash.Resource,
    domain: AshEnterprise.Provenance.GoldenValueTest.FailingDomain,
    data_layer: Ash.DataLayer.Ets,
    primary_read_warning?: false

  ets do
    private? true
  end

  actions do
    read :read do
      primary? true
      prepare fn query, _context -> Ash.Query.add_error(query, "storage unavailable") end
    end
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshEnterprise.Provenance.GoldenValueTest.FailingSourceRegistry do
  @moduledoc """
  The host registry, with the source object's token answered by a resource whose
  read fails. Test-only: it never answers a production address.
  """

  alias AshEnterprise.Provenance.Registry

  def resource("source_object"), do: {:ok, AshEnterprise.Provenance.GoldenValueTest.FailingSource}
  def resource(token), do: Registry.resource(token)

  def token(resource), do: Registry.token(resource)

  def tenancy(resource), do: Registry.tenancy(resource)

  def explainers_for(resource, field), do: Registry.explainers_for(resource, field)
end

defmodule AshEnterprise.Provenance.GoldenValueTest do
  @moduledoc """
  A person's folded `name` and `email` explain themselves (ADR 0078, section 4):
  the survivorship step, the statement that stands and what its origin names,
  the competing statements by source and date only, each merge as its
  `merge_provenance` recorded it, and the write's correlation id. Every record
  is read as the reader, so what the reader may not read is an `:unreadable` gap
  that names nothing, and an erased person or merged record is `:erased` with
  the erase's receipt.

  The negative cases come first: no read of the person, no grant that reads the
  rule set, a merged record the reader may not read (whether its statement
  stood or lost), a source the reader may not read, an erased person, an erased
  merged record with no address left, a reader without the receipt grant.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Erasure
  alias AshEnterprise.Erasure.PersonErasure
  alias AshEnterprise.Integration.{Landing, LinkedAccount, SourceRecord}
  alias AshEnterprise.Mdm.{AttributeAssertion, MatchRuleSet}
  alias AshEnterprise.Platform.Correlation
  alias AshEnterprise.Provenance

  require Ash.Query

  @domain "golden-value.synthetic.test"
  @t1 ~U[2026-01-01 00:00:00.000000Z]
  @t2 ~U[2026-02-01 00:00:00.000000Z]
  @projector "AshEnterprise.Canonical.Projections.Gmail"

  setup do
    Correlation.start_new()
    %{operator: tenant!(operator?: true)}
  end

  defp reader!(operator, grants) do
    member!(
      operator,
      "Golden reader #{System.unique_integer([:positive])}",
      [{Person, :read, :basic}] ++ grants
    )
  end

  defp steward_grants do
    [{MatchRuleSet, :read, :global}, {EventLog, :read, :global}]
  end

  defp email(label), do: "#{label}-#{System.unique_integer([:positive])}@#{@domain}"

  # The projector's write path: the person upsert states what the source said.
  defp project!(owner, email, name, source, observed_at, origin \\ %{}) do
    Person
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      Map.merge(
        %{
          email: email,
          name: name,
          statement_source: source,
          statement_observed_at: observed_at,
          owner_id: owner.user.id,
          owning_business_unit_id: owner.user.owning_business_unit_id
        },
        origin
      ),
      tenant: owner.tenant,
      authorize?: false
    )
    |> Ash.create!(upsert?: true, upsert_identity: :unique_email_bidx, upsert_fields: [])
  end

  defp merge!(tenant, loser, survivor) do
    loser
    |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: survivor.id},
      tenant: tenant,
      authorize?: false
    )
    |> Ash.update!(tenant: tenant, authorize?: false)
  end

  defp reload!(tenant, person), do: Ash.get!(Person, person.id, tenant: tenant, authorize?: false)

  defp statements(tenant, person) do
    AttributeAssertion
    |> Ash.Query.filter(golden_id == ^person.id)
    |> Ash.read!(tenant: tenant, authorize?: false)
  end

  defp explain(reader, person, attribute) do
    Provenance.explain("#{Provenance.base()}/person/#{person.id}##{attribute}",
      actor: reader.actor,
      tenant: reader.tenant
    )
  end

  defp explanation!(reader, person, attribute) do
    assert {:ok, %{explanation: explanation} = result} = explain(reader, person, attribute)
    {explanation, result}
  end

  defp gaps(explanation, kind), do: Enum.filter(explanation.gaps, &(&1.kind == kind))

  defp steps(explanation, relation),
    do: Enum.filter(explanation.steps, &(&1.relation == relation))

  defp survivorship?(explanation) do
    Enum.any?(
      explanation.steps,
      &(&1.activity && String.starts_with?(&1.activity, "survivorship:"))
    )
  end

  defp erase!(operator, email) do
    assert {:ok, _receipt} =
             Erasure.erase_person(email, email, "golden value test",
               actor: operator.actor,
               tenant: operator.tenant
             )
  end

  defp rank_rule_set!(operator, survivorship) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      %{
        golden_resource: "AshEnterprise.Canonical.Person",
        rules: [
          %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0}
        ],
        survivorship: survivorship
      },
      tenant: operator.tenant,
      authorize?: false
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: operator.tenant, authorize?: false)
    |> Ash.update!()
  end

  describe "what the reader may not read" do
    test "a person the reader cannot read is not found, whatever their statements", %{
      operator: operator
    } do
      owner = reader!(operator, steward_grants())
      outsider = reader!(operator, steward_grants())
      person = project!(owner, email("hidden"), "Hidden Person", "gmail", @t1)

      nobody = %{person | id: Ash.UUID.generate()}

      for attribute <- ["name", "email"] do
        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
                 explain(outsider, person, attribute)

        # The same answer as for no person at all.
        assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
                 explain(outsider, nobody, attribute)
      end
    end

    test "without a grant that reads the rule set, the value is unreadable and names nothing", %{
      operator: operator
    } do
      reader = reader!(operator, [])
      address = email("noscope")
      person = project!(reader, address, "No Scope", "gmail", @t1)
      [statement | _] = statements(reader.tenant, person)

      for attribute <- ["name", "email"] do
        {explanation, result} = explanation!(reader, person, attribute)

        assert [gap] = gaps(explanation, :unreadable)
        assert gap.of.attribute == attribute
        assert is_nil(gap.receipt) and is_nil(gap.summary)
        refute survivorship?(explanation)

        text = inspect(result)
        refute text =~ statement.id
        refute text =~ address
        refute text =~ "gmail"
      end
    end

    test "a merged record the reader cannot read stands: unreadable, and the record is not named",
         %{operator: operator} do
      reader = reader!(operator, steward_grants())
      survivor = project!(reader, email("survivor"), nil, "gmail", @t1)
      # Owned by someone else: Person is owner-only, so the reader cannot read it.
      loser = project!(operator, email("loser"), "Taken Name", "crm", @t1)
      merge!(operator.tenant, loser, survivor)
      assert reload!(operator.tenant, survivor).name == "Taken Name"

      {explanation, result} = explanation!(reader, survivor, "name")

      assert [_gap] = gaps(explanation, :unreadable)
      refute survivorship?(explanation)
      refute inspect(result) =~ loser.id
      refute inspect(result) =~ "crm"
      refute inspect(result) =~ "Taken Name"
    end

    test "a merged record the reader cannot read lost: answered, with one unreadable gap", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants())
      survivor = project!(reader, email("mine"), "Mine", "gmail", @t1)
      # Owned by someone else, and its name loses to the survivor's.
      loser = project!(operator, email("theirs"), "Theirs", "crm", @t1)
      merge!(operator.tenant, loser, survivor)
      assert reload!(operator.tenant, survivor).name == "Mine"

      {explanation, result} = explanation!(reader, survivor, "name")

      # The value is explained from what the reader can read...
      assert survivorship?(explanation)
      # ...and the answer says something it cannot read competed, naming nothing.
      assert [gap] = gaps(explanation, :unreadable)
      assert is_nil(gap.summary) and is_nil(gap.receipt)
      refute Enum.any?(explanation.steps, &(&1.activity == "mdm_merge:" <> loser.id))
      refute inspect(result) =~ loser.id
      refute inspect(result) =~ "Theirs"
      refute inspect(result) =~ "crm"
    end

    test "a merge step names no source of a statement on a record the reader cannot read", %{
      operator: operator
    } do
      rank_rule_set!(operator, %{"default" => "most_recent"})
      reader = reader!(operator, steward_grants())
      # M, owned by someone else, is absorbed by L, which the reader owns: M's
      # name stands on L.
      hidden = project!(operator, email("hidden-m"), "Hidden Name", "hiddensrc", @t1)
      middle = project!(reader, email("middle-l"), nil, "gmail", @t1)
      merge!(operator.tenant, hidden, middle)
      # L is absorbed by G: L's merge records M's statement (and its source) as
      # the one that stood, over L's whole chain.
      golden_address = email("golden-g")
      golden = project!(reader, golden_address, nil, "slack", @t1)
      merge!(operator.tenant, reload!(operator.tenant, middle), golden)

      %{"winners" => %{"name" => winner}} =
        reload!(operator.tenant, middle).merge_provenance

      assert winner["source"] == "hiddensrc"

      # A newer statement the reader can read now holds G's name, so the answer
      # is given, and L's merge step is in it.
      project!(reader, golden_address, "Newer Name", "gmail", @t2)
      assert reload!(operator.tenant, golden).name == "Newer Name"

      {explanation, result} = explanation!(reader, golden, "name")

      assert survivorship?(explanation)

      assert [merge] =
               Enum.filter(steps(explanation, :used), &(&1.activity == "mdm_merge:" <> middle.id))

      assert merge.summary =~ "the merged record's name stood"
      assert merge.summary =~ "without a source"
      refute inspect(result) =~ "hiddensrc"
      refute inspect(result) =~ hidden.id
      refute inspect(result) =~ "Hidden Name"
      # M competed unseen: the answer says so, naming nothing.
      assert [_gap] = gaps(explanation, :unreadable)
    end

    test "every merged record readable: no unreadable gap", %{operator: operator} do
      reader = reader!(operator, steward_grants())
      survivor = project!(reader, email("mine-too"), "Mine Too", "gmail", @t1)
      loser = project!(reader, email("also-mine"), "Also Mine", "crm", @t1)
      merge!(operator.tenant, loser, survivor)

      {explanation, _result} = explanation!(reader, survivor, "name")

      assert survivorship?(explanation)
      assert gaps(explanation, :unreadable) == []
      assert Enum.any?(explanation.steps, &(&1.activity == "mdm_merge:" <> loser.id))
    end

    test "a source the reader cannot read is an unreadable gap with no identifier", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants())
      source_object_id = Ash.UUID.generate()

      person =
        project!(reader, email("source"), "Sourced", "gmail", @t1, %{
          statement_source_object_id: source_object_id,
          statement_projector: @projector
        })

      {explanation, result} = explanation!(reader, person, "name")

      assert survivorship?(explanation)
      assert [_gap] = gaps(explanation, :unreadable)
      refute Enum.any?(explanation.steps, &(&1.relation == :had_primary_source))
      refute inspect(result) =~ source_object_id
      # The projector is not a record: it is named.
      assert Enum.any?(steps(explanation, :was_attributed_to), &(&1.agent_label == @projector))
    end

    test "a source whose read errors is a failed gap, not unreadable", %{operator: operator} do
      reader = reader!(operator, steward_grants())
      source_object_id = Ash.UUID.generate()

      person =
        project!(reader, email("source-errors"), "Sourced Again", "gmail", @t1, %{
          statement_source_object_id: source_object_id,
          statement_projector: @projector
        })

      # The host registry, except that the source object's read errors.
      assert {:ok, %{explanation: explanation} = result} =
               Provenance.Walk.explain("#{Provenance.base()}/person/#{person.id}#name",
                 actor: reader.actor,
                 tenant: reader.tenant,
                 registry: AshEnterprise.Provenance.GoldenValueTest.FailingSourceRegistry
               )

      assert survivorship?(explanation)
      assert [failed] = gaps(explanation, :failed)
      assert failed.summary =~ "could not be read"
      assert gaps(explanation, :unreadable) == []
      refute Enum.any?(explanation.steps, &(&1.relation == :had_primary_source))
      refute inspect(result) =~ source_object_id
      refute inspect(result) =~ "storage unavailable"
    end

    test "a hidden value passes to the generic explainers, which mask it" do
      subject = %{
        address: nil,
        resource: Person,
        record: %{merged: false},
        field: :name,
        value: %Ash.ForbiddenField{field: :name, type: :attribute}
      }

      assert :pass = Provenance.Explainers.GoldenValue.explain(subject, %{})
    end
  end

  describe "erased" do
    test "an erased person is erased, with the receipt for a reader who may read one", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants() ++ [{PersonErasure, :read, :global}])
      address = email("erased")
      person = project!(reader, address, "Erased Person", "gmail", @t1)

      erase!(operator, address)

      receipt =
        PersonErasure
        |> Ash.Query.sort(inserted_at: :desc)
        |> Ash.read_first!(tenant: operator.tenant, authorize?: false)

      {explanation, result} = explanation!(reader, person, "email")

      assert [gap] = gaps(explanation, :erased)
      assert gap.receipt == "person_erasure:" <> receipt.id
      # The MDM explainer passes an erased person: nothing says no statement
      # stands, and the write history still answers.
      assert gaps(explanation, :unreadable) == []
      refute survivorship?(explanation)
      refute inspect(result) =~ address
      refute inspect(result) =~ "Erased Person"
    end

    test "without the receipt grant, erased and nothing more", %{operator: operator} do
      reader = reader!(operator, steward_grants())
      address = email("erased-noreceipt")
      person = project!(reader, address, "Gone", "gmail", @t1)

      erase!(operator, address)

      {explanation, result} = explanation!(reader, person, "email")

      assert [gap] = gaps(explanation, :erased)
      assert is_nil(gap.receipt)
      refute inspect(result) =~ "person_erasure:"
      refute inspect(result) =~ address
    end

    test "without the receipt grant, an erased name is erased too, as the address is", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants())
      address = email("erased-name")
      person = project!(reader, address, "Gone Name", "gmail", @t1)

      erase!(operator, address)

      for attribute <- ["name", "email"] do
        {explanation, result} = explanation!(reader, person, attribute)

        assert [gap] = gaps(explanation, :erased)
        assert is_nil(gap.receipt)
        refute inspect(result) =~ "person_erasure:"
        refute inspect(result) =~ "Gone Name"
        refute inspect(result) =~ address
      end
    end

    test "a merged record whose address the merge released, then erased: erased, with the receipt",
         %{operator: operator} do
      rank_rule_set!(operator, %{
        "default" => "non_null",
        "attributes" => %{"email" => %{"strategy" => "source_rank"}},
        "source_rank" => ["crm", "gmail"]
      })

      reader = reader!(operator, steward_grants() ++ [{PersonErasure, :read, :global}])
      own_address = email("keeper")
      released = email("released")
      survivor = project!(reader, own_address, "Keeper", "gmail", @t1)
      loser = project!(reader, released, nil, "crm", @t1)
      # The survivor takes the loser's address (crm ranks first), so the merge
      # releases it from the loser.
      merge!(operator.tenant, loser, survivor)
      assert is_nil(reload!(operator.tenant, loser).email)

      # A newer crm statement gives the survivor its own address back.
      AshEnterprise.Mdm.Refold.assert!(operator.tenant, survivor.id, %{"email" => own_address}, %{
        origin_kind: :import,
        source: "crm",
        origin_ref: %{"source" => "crm"},
        observed_at: @t2
      })

      AshEnterprise.Mdm.Refold.refold!(operator.tenant, survivor.id)

      erase!(operator, released)
      erased_loser = reload!(operator.tenant, loser)
      assert is_nil(erased_loser.email) and is_nil(erased_loser.merge_provenance)

      receipt =
        PersonErasure
        |> Ash.Query.sort(inserted_at: :desc)
        |> Ash.read_first!(tenant: operator.tenant, authorize?: false)

      for attribute <- ["email", "name"] do
        {explanation, result} = explanation!(reader, survivor, attribute)

        assert [gap] = gaps(explanation, :erased)
        assert gap.receipt == "person_erasure:" <> receipt.id
        refute Enum.any?(explanation.gaps, &(&1.summary =~ "did not record which value stood"))
        refute inspect(result) =~ released
      end
    end

    test "a merged record erased by its address is erased, with the receipt", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants() ++ [{PersonErasure, :read, :global}])
      survivor = project!(reader, email("keeper"), nil, "gmail", @t1)
      loser_address = email("merged-away")
      loser = project!(reader, loser_address, "Merged Name", "crm", @t1)
      merge!(operator.tenant, loser, survivor)

      erase!(operator, loser_address)
      assert is_nil(reload!(operator.tenant, survivor).name)

      receipt =
        PersonErasure
        |> Ash.Query.sort(inserted_at: :desc)
        |> Ash.read_first!(tenant: operator.tenant, authorize?: false)

      {explanation, result} = explanation!(reader, survivor, "name")

      assert [gap] = gaps(explanation, :erased)
      assert gap.receipt == "person_erasure:" <> receipt.id
      refute inspect(result) =~ "Merged Name"
      refute inspect(result) =~ loser_address
    end
  end

  describe "the answer" do
    test "names the standing statement, its source object, projector and correlation", %{
      operator: operator
    } do
      account =
        LinkedAccount.link!(
          %{
            provider_config_key: "google-mail",
            connection_id: "golden-#{System.unique_integer()}"
          },
          actor: operator.actor,
          tenant: operator.tenant
        )

      {:ok, scope} = Landing.open(account)

      {:ok, landed} =
        Landing.land(
          %SourceRecord{
            external_system: "gmail",
            external_id: "#{account.id}:golden-1",
            stream: "gmail.messages",
            raw_payload: %{"snippet" => "synthetic"},
            fetched_at: @t1,
            source_metadata: %{"linked_account_id" => account.id}
          },
          scope: scope
        )

      person =
        project!(operator, email("projected"), "Projected Name", "gmail", @t1, %{
          statement_source_object_id: landed.id,
          statement_projector: @projector
        })

      [statement] = Enum.filter(statements(operator.tenant, person), &(&1.attribute == "name"))
      correlation_id = statement.origin_ref["correlation_id"]
      assert statement.origin_ref["source_object_id"] == landed.id
      assert statement.origin_ref["projector"] == @projector
      assert {:ok, _uuid} = Ecto.UUID.cast(correlation_id)

      {explanation, result} = explanation!(operator, person, "name")

      assert survivorship?(explanation)
      assert [derived] = steps(explanation, :was_derived_from)
      assert derived.antecedent.type == "attribute_assertion"
      assert derived.antecedent.id == statement.id

      assert [source] = steps(explanation, :had_primary_source)
      assert source.antecedent.type == "source_object"
      assert source.antecedent.id == landed.id

      assert Enum.any?(steps(explanation, :was_attributed_to), &(&1.agent_label == @projector))

      activity = "correlation:" <> correlation_id
      assert Enum.any?(explanation.steps, &(&1.activity == activity))
      assert result.correlation_ids[activity] == correlation_id
    end

    test "competing statements are sources and dates, never values", %{operator: operator} do
      reader = reader!(operator, steward_grants())
      address = email("competing")
      person = project!(reader, address, "First Name", "gmail", @t1)
      project!(reader, address, "Second Name", "slack", @t2)

      {explanation, result} = explanation!(reader, person, "name")

      assert survivorship?(explanation)
      competed = steps(explanation, :used)
      assert competed != []
      assert Enum.all?(competed, &is_nil(&1.value))
      assert Enum.all?(competed, &(&1.at in [@t1, @t2]))
      refute inspect(result) =~ "First Name"
      refute inspect(result) =~ "Second Name"
    end

    test "the sealed address is matched through its blind index and never shown", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants())
      address = email("sealed")
      person = project!(reader, address, nil, "gmail", @t1)

      {explanation, result} = explanation!(reader, person, "email")

      assert survivorship?(explanation)
      assert [derived] = steps(explanation, :was_derived_from)
      assert derived.antecedent.type == "attribute_assertion"
      refute inspect(result) =~ address
      refute inspect(result) =~ String.upcase(address)
    end

    test "a merge is read from merge_provenance: which side stood, and under which rule set", %{
      operator: operator
    } do
      rule_set =
        MatchRuleSet
        |> Ash.Changeset.for_create(
          :draft,
          %{
            golden_resource: "AshEnterprise.Canonical.Person",
            rules: [
              %{
                "name" => "email_exact",
                "kind" => "exact",
                "fields" => ["email"],
                "weight" => 1.0
              }
            ],
            survivorship: %{"default" => "non_null"}
          },
          tenant: operator.tenant,
          authorize?: false
        )
        |> Ash.create!(tenant: operator.tenant, authorize?: false)
        |> Ash.Changeset.for_update(:activate, %{}, tenant: operator.tenant, authorize?: false)
        |> Ash.update!(tenant: operator.tenant, authorize?: false)

      reader = reader!(operator, steward_grants())
      survivor = project!(reader, email("left"), nil, "gmail", @t1)
      loser = project!(reader, email("right"), "Kept From Merge", "crm", @t1)
      merge!(operator.tenant, loser, survivor)

      {explanation, result} = explanation!(reader, survivor, "name")

      assert survivorship?(explanation)

      assert [merge] =
               Enum.filter(steps(explanation, :used), &(&1.activity == "mdm_merge:" <> loser.id))

      assert merge.entity.type == "person"
      assert merge.entity.id == loser.id
      assert merge.summary =~ "the merged record's name stood"
      assert merge.summary =~ "from crm"
      assert merge.plan.key == "AshEnterprise.Canonical.Person"

      assert merge.plan.hash8 ==
               String.slice(String.replace_prefix(rule_set.content_hash, "sha256:", ""), 0, 8)

      refute inspect(result) =~ "Kept From Merge"
    end

    test "a person with no statements passes, and the audit explainer answers", %{
      operator: operator
    } do
      reader = reader!(operator, steward_grants())

      person =
        Person
        |> Ash.Changeset.for_create(
          :upsert_from_source,
          %{
            email: email("plain"),
            name: "Plain",
            owner_id: reader.user.id,
            owning_business_unit_id: reader.user.owning_business_unit_id
          },
          tenant: reader.tenant,
          authorize?: false
        )
        |> Ash.create!()

      assert statements(reader.tenant, person) == []

      {explanation, _result} = explanation!(reader, person, "name")

      refute survivorship?(explanation)
      assert [generated] = steps(explanation, :was_generated_by)
      assert String.starts_with?(generated.activity, "audit_event:")
    end
  end
end
