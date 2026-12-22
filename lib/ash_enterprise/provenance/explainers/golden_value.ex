defmodule AshEnterprise.Provenance.Explainers.GoldenValue do
  @moduledoc """
  Where a person's `name` or `email` came from (ADR 0078, section 4): the MDM
  package explainer for `Canonical.Person`. Both are the fold of the person's
  attribute statements through the merge chain (`AshEnterprise.Mdm.Refold`), so
  the answer is the package's (`AshMdm.Explain.statement/4`): the survivorship
  step under the governing rule set, the statement that stands and what its
  origin names (the source object, the projector), and the statements that
  competed, by source and date only. This module adds what the host
  records beside it: each merge into the person as its `merge_provenance`
  recorded it, and the correlation id of the write that made the standing
  statement.

  ## Read as the reader

  The package reads nothing. Every record it is given is read here as the
  reader, through the resource's own read: the absorbed people (Person is
  owner-only), the statements (readable only for people the reader may read)
  and the rule set. So the fold is recomputed from what the reader can read, and
  it is checked against the value the person holds before anything is said:

    * the address is sealed, so the standing statement is matched to it through
      the person's blind index (`email_bidx`, `AshEnterprise.Erasure.BlindIndex`),
      never by unsealing it;
    * when the reader's fold does not reach the held value, a statement or a
      merged record the reader may not read stands, and the answer is one
      `:unreadable` gap that names nothing. So is it when the reader holds no
      grant that reads the rule set (`:unreadable` without scope);
    * when it does reach it but a record merged into the person is one the
      reader may not read, that record's statements competed unseen: the
      answer is given, with one `:unreadable` gap that names nothing, so it
      never reads as complete;
    * the dispatch then goes on to the audit explainer, which answers at
      `:record` granularity as before.

  ## What it passes

  A person with no statement the reader can read (nothing was ever folded for
  them, or nothing the reader may see), a person absorbed by a merge (its row is not a fold), a person who was erased
  (the walk's `:erased` gap carries the receipt, and the write history still
  answers), and a value the reader may not see. An absorbed person who was
  erased is an `:erased` gap here, with the erase's receipt for a reader who
  may read one.

  Erased means a person erase shredded the person's erasure scope
  (`AshEnterprise.Erasure.PersonErasure.erased_person?/2`), not only that the
  address reads as shredded: a merged record whose address the merge released
  holds none, and is erased all the same.
  """

  @behaviour AshEnterprise.Provenance.Explainer

  require Ash.Query

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Erasure.{BlindIndex, PersonErasure}
  alias AshEnterprise.Mdm
  alias AshEnterprise.Mdm.{AttributeAssertion, MatchRuleSet, People, Refold}
  alias AshEnterprise.Provenance.Walk
  alias AshEnterprise.Security.ActorContext
  alias AshMdm.{Assertions, Explain}
  alias AshProvenance.{Address, Gap, Plan, Step}

  @fields [:name, :email]
  @not_there [Ash.Error.Query.NotFound, Ash.Error.Query.InvalidFilterValue]

  @impl true
  def explain(%{resource: Person, field: field, value: value, record: record} = subject, ctx)
      when field in @fields do
    cond do
      match?(%Ash.ForbiddenField{}, value) -> :pass
      erased?(record, ctx) -> :pass
      record.merged -> :pass
      true -> golden(subject, ctx)
    end
  end

  def explain(_subject, _ctx), do: :pass

  defp golden(%{record: golden, field: field} = subject, ctx) do
    opts = [actor: ctx.actor, tenant: ctx.tenant]
    attribute = Atom.to_string(field)

    with {:ok, absorbed} <- absorbed([golden.id], opts, []),
         depths = Assertions.chain_depths(golden.id, Enum.map(absorbed, &{&1.id, &1.master_id})),
         {:ok, statements} <- statements(Map.keys(depths), opts) do
      # A fold records every value the golden holds as a statement, so a golden
      # with any statement the reader can read is one MDM folds; one with none
      # was never folded and is the generic explainers' to answer.
      if statements == [],
        do: :pass,
        else: {:ok, answer(subject, attribute, statements, depths, absorbed, ctx)}
    else
      {:error, _reason} -> {:ok, gaps_only(Gap.new!(kind: :failed, of: subject.address))}
    end
  end

  defp answer(subject, attribute, statements, depths, absorbed, ctx) do
    case rule_set(ctx) do
      {:ok, rule_set} ->
        standing =
          Assertions.standing(Refold.policy(rule_set), statements,
            depths: depths,
            incumbent: &Refold.held?/1
          )

        if holds?(subject, standing.merged[attribute], ctx) do
          explained(subject, attribute, statements, depths, rule_set, standing, absorbed, ctx)
        else
          gaps_only(Gap.new!(kind: :unreadable, of: subject.address))
        end

      :unreadable ->
        gaps_only(Gap.new!(kind: :unreadable, of: subject.address))

      :failed ->
        gaps_only(Gap.new!(kind: :failed, of: subject.address))
    end
  end

  defp explained(subject, attribute, statements, depths, rule_set, standing, absorbed, ctx) do
    {:ok, explanation} =
      Explain.statement(
        subject.record.id,
        attribute,
        %{assertions: statements, rule_set: rule_set},
        base: ctx.base,
        types: types(subject),
        policy: Refold.policy(nil),
        depths: depths,
        incumbent: &Refold.held?/1,
        readable?: &readable?(&1, ctx)
      )

    read_ids = MapSet.new(statements, & &1.id)
    {merge_steps, merge_gaps} = merges(absorbed, subject, attribute, read_ids, ctx)

    {written, correlation_ids} =
      written(Map.get(standing.statements, attribute), subject, ctx)

    %{
      steps: explanation.steps ++ written ++ merge_steps,
      gaps: explanation.gaps ++ merge_gaps ++ hidden_merged(absorbed, subject, ctx),
      antecedents: [],
      correlation_ids: correlation_ids
    }
  end

  # -- The records the fold reads, read as the reader ---------------------

  # Every person a merge folded into the golden, through the chain, as the fold
  # finds them (`Refold`), but only those the reader may read.
  defp absorbed([], _opts, found), do: {:ok, found}

  defp absorbed(frontier, opts, found) do
    seen = MapSet.new(found, & &1.id)

    query = Ash.Query.filter(Person, merged == true and master_id in ^frontier)

    case Person.read(Keyword.put(opts, :query, query)) do
      {:ok, people} ->
        new = Enum.reject(people, &MapSet.member?(seen, &1.id))
        absorbed(Enum.map(new, & &1.id), opts, found ++ new)

      {:error, error} ->
        {:error, error}
    end
  end

  # One `:unreadable` gap, naming nothing, when the merge chain holds a record
  # the reader's read did not find: its statements competed, and the answer
  # must not read as complete without them. The chain is counted with
  # authorization off (`Refold.absorbed_ids/2`); only whether one is missing
  # is said.
  defp hidden_merged(absorbed, subject, ctx) do
    read = MapSet.new(absorbed, & &1.id)

    if Enum.all?(Refold.absorbed_ids(ctx.tenant, subject.record.id), &MapSet.member?(read, &1)),
      do: [],
      else: [Gap.new!(kind: :unreadable, of: subject.address)]
  end

  defp statements(golden_ids, opts) do
    query =
      Ash.Query.filter(
        AttributeAssertion,
        golden_resource == ^People.golden_resource() and golden_id in ^golden_ids and
          attribute in ^Refold.attributes()
      )

    Mdm.list_statements(Keyword.put(opts, :query, query))
  end

  # The governing rule set as the reader reads it. None found is the default
  # policy only for a reader whose grant reaches every rule set; for anyone else
  # it may be one they cannot read, and the fold cannot be told apart.
  defp rule_set(ctx) do
    case Refold.governing_rule_set(actor: ctx.actor, tenant: ctx.tenant) do
      {:ok, nil} -> if rule_sets_readable?(ctx), do: {:ok, nil}, else: :unreadable
      {:ok, rule_set} -> {:ok, rule_set}
      {:error, %Ash.Error.Forbidden{}} -> :unreadable
      {:error, _other} -> :failed
    end
  end

  defp rule_sets_readable?(ctx), do: global_read?(ctx, MatchRuleSet)

  defp global_read?(ctx, resource) do
    context = ActorContext.for_actor(ctx.actor)

    context.system? or
      match?(
        %AshPlatform.Security.ActorContext.Grant{global?: true},
        ActorContext.grant(context, resource, :read)
      )
  end

  # Whether the value the fold stands on is the one the person holds. The
  # address is compared through its blind index, as the person's identity
  # finds it, so the sealed column is never opened here.
  defp holds?(%{field: :email, record: golden}, value, ctx) do
    BlindIndex.of(ctx.tenant, value) == golden.email_bidx
  end

  defp holds?(%{field: :name, record: golden}, value, _ctx), do: value == golden.name

  # A record an origin names is readable when the reader's own read of it finds
  # it. A refused read and a missing row are both `false` (a `:unreadable` gap
  # that names nothing, as the walk reads them); a read that errored is
  # `{:error, :failed}`, a `:failed` gap, never passed off as "not yours".
  defp readable?(%Address{type: type} = address, ctx) do
    case ctx.registry.resource(type) do
      {:ok, resource} -> origin_read(address, resource, ctx)
      :error -> false
    end
  end

  # The reader's read through the resource's primary read, as
  # `Walk.read_subject/3` reads it, but telling an error apart from a refusal or
  # no row (the walk answers all three as one NotFound). A key the address cannot
  # name on its own is the walk's to read.
  defp origin_read(%Address{id: id} = address, resource, ctx) do
    case Ash.Resource.Info.primary_key(resource) do
      [key] when is_binary(id) -> read_by_key(resource, key, id, ctx)
      _composite_key -> match?({:ok, _subject}, Walk.read_subject(address, resource, ctx))
    end
  end

  defp read_by_key(resource, key, id, ctx) do
    primary = Ash.Resource.Info.primary_action(resource, :read).name

    resource
    |> Ash.Query.for_read(primary, %{}, actor: ctx.actor, tenant: ctx.tenant)
    |> Ash.Query.filter_input(%{key => id})
    |> Ash.read(actor: ctx.actor, tenant: ctx.tenant)
    |> case do
      {:ok, [_record]} -> true
      {:ok, _none} -> false
      {:error, error} -> if refused?(error), do: false, else: {:error, :failed}
    end
  end

  # Refused, or not there (a missing row, or an id that cannot name one).
  defp refused?(%Ash.Error.Forbidden{}), do: true

  defp refused?(%Ash.Error.Invalid{errors: [_ | _] = errors}),
    do: Enum.all?(errors, &match?(%{__struct__: s} when s in @not_there, &1))

  defp refused?(_error), do: false

  # -- What the host recorded beside the statements -----------------------

  # The write that made the standing statement, joined to its audit events by
  # its correlation id, for a reader who may read those events.
  defp written(
         %{id: id, origin_ref: %{"correlation_id" => correlation_id}} = statement,
         subject,
         ctx
       )
       when is_binary(correlation_id) do
    with {:ok, correlation_id} <- Ecto.UUID.cast(correlation_id),
         true <- global_read?(ctx, AshEnterprise.Audit.EventLog) do
      activity = "correlation:" <> correlation_id

      step =
        Step.new!(
          relation: :was_generated_by,
          entity: address!(subject, "attribute_assertion", id, "value"),
          activity: activity,
          at: Map.get(statement, :inserted_at),
          granularity: :record,
          summary: "the write that recorded the standing statement"
        )

      {[step], %{activity => correlation_id}}
    else
      _no_correlation_or_no_audit_read -> {[], %{}}
    end
  end

  defp written(_statement, _subject, _ctx), do: {[], %{}}

  # Each merge into the golden, as the merge recorded it (`merge_provenance`):
  # which side's statement stood for this field, under which strategy and rule
  # set. A merged person who was erased is an `:erased` gap: the erase blanked
  # what the merge recorded. `read_ids` are the statements the reader read.
  defp merges(absorbed, subject, attribute, read_ids, ctx) do
    absorbed
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce({[], []}, fn person, {steps, gaps} ->
      case merge(person, subject, attribute, read_ids, ctx) do
        {:step, step} -> {steps ++ [step], gaps}
        {:gap, gap} -> {steps, gaps ++ [gap]}
      end
    end)
  end

  defp merge(person, subject, attribute, read_ids, ctx) do
    provenance = person.merge_provenance || %{}

    cond do
      erased?(person, ctx) ->
        {:gap,
         Gap.new!(
           kind: :erased,
           of: subject.address,
           receipt: Walk.receipt(person.erasure_scope_id, ctx),
           summary: "a record merged into this one was erased"
         )}

      is_map(get_in(provenance, ["winners", attribute])) ->
        {:step, merge_step(person, provenance, attribute, subject, read_ids, ctx)}

      true ->
        {:gap,
         Gap.new!(
           kind: :not_recorded,
           of: subject.address,
           summary: "a merge into this record did not record which value stood"
         )}
    end
  end

  defp merge_step(person, provenance, attribute, subject, read_ids, ctx) do
    winner = provenance["winners"][attribute]

    Step.new!(
      relation: :used,
      entity: address!(subject, subject.address.type, person.id, nil),
      activity: "mdm_merge:" <> to_string(person.id),
      plan: merge_plan(provenance, ctx),
      granularity: :record,
      summary: merge_summary(winner, attribute, provenance, read_ids)
    )
  end

  # The merge recorded the winning statement's source over the loser's whole
  # chain, which can hold a record the reader may not read. The source is
  # named only when the reader read that statement; otherwise the merged
  # record's value stood without a source.
  defp merge_summary(winner, attribute, provenance, read_ids) do
    side =
      case winner["winner"] do
        "survivor" -> "this record's #{attribute} stood"
        "loser" -> "the merged record's #{attribute} stood"
        _neither -> "neither record held a #{attribute}"
      end

    source =
      cond do
        not is_binary(winner["source"]) -> ""
        MapSet.member?(read_ids, winner["assertion_id"]) -> ", from #{winner["source"]}"
        true -> ", without a source"
      end

    policy = if provenance["rule_set_id"], do: "", else: "; no rule set, the default policy"

    "merged into this record: #{side} (#{winner["strategy"] || "non_null"}#{source})#{policy}"
  end

  # The rule set the merge ran under, named by the hash the merge recorded, for
  # a reader who may read that rule set.
  defp merge_plan(%{"rule_set_id" => id} = provenance, ctx) when is_binary(id) do
    with {:ok, %{} = rule_set} <-
           MatchRuleSet.by_id(id, actor: ctx.actor, tenant: ctx.tenant),
         {:ok, plan} <-
           Plan.new(
             key: rule_set_key(rule_set),
             version: to_string(rule_set.version),
             hash8: hash8(provenance["rule_set_content_hash"])
           ) do
      plan
    else
      _unreadable_or_invalid -> nil
    end
  end

  defp merge_plan(_provenance, _ctx), do: nil

  defp rule_set_key(%{scope: scope} = rule_set) when is_binary(scope) and scope != "",
    do: "#{rule_set.golden_resource}/#{scope}"

  defp rule_set_key(rule_set), do: to_string(rule_set.golden_resource)

  defp hash8(hash) when is_binary(hash) do
    hex = hash |> String.replace_prefix("sha256:", "") |> String.downcase()
    if Regex.match?(~r/\A[0-9a-f]{8}/, hex), do: String.slice(hex, 0, 8)
  end

  defp hash8(_hash), do: nil

  # -- Shared --------------------------------------------------------------

  # Erasing a person by address shreds their scope, so the sealed address reads
  # as shredded and the row's other personal columns are blanked. A merged
  # record whose address the merge released has no address to read as
  # shredded: the shredded scope is what says it was erased.
  defp erased?(person, ctx), do: PersonErasure.erased_person?(person, ctx.tenant)

  defp types(subject) do
    [
      golden: subject.address.type,
      assertion: "attribute_assertion",
      source_object: "source_object",
      source_record: "source_record",
      staged_record: "staged_record"
    ]
  end

  defp address!(subject, type, id, attribute) do
    Address.new!(base: subject.address.base, type: type, id: to_string(id), attribute: attribute)
  end

  defp gaps_only(gap), do: %{steps: [], gaps: [gap], antecedents: [], correlation_ids: %{}}
end
