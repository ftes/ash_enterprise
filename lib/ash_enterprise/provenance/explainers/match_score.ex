defmodule AshEnterprise.Provenance.Explainers.MatchScore do
  @moduledoc """
  Why two records matched (ADR 0078, section 4): the MDM package explainer for
  a match candidate's `score`. The answer is the package's
  (`AshMdm.Explain.match/3`): the scoring the candidate records, under the rule
  set it was scored under, and each value a rule compared on either side, named
  by a keyed digest and never shown.

  ## The rule set it was scored under

  A candidate does not name its rule set; the import batch its staged record
  came in does (`ImportBatch.rule_set_id` and `rule_set_content_hash`, pinned
  when the batch opened). That rule set is the plan, and only while its content
  hash is still the one the batch pinned: a rule set that changed since, or a
  pair of goldens (which no batch scored), is a `:not_recorded` gap, and the
  compared values are not listed.

  ## Read as the reader

  The package reads nothing. The staged record, its batch, the rule set and
  each golden are read here as the reader, through each resource's own read:

    * a record the reader may not read is `:unreadable`, a gap that names
      nothing, whether it is hidden or gone;
    * a golden who was erased is `:erased`, with the erase's receipt for a
      reader who may read one (`AshEnterprise.Provenance.Walk.receipt/2`). The
      erase deleted the staged rows that carried the person's address, so a
      staged row gone beside an erased golden is `:erased` too, and the answer
      is that one gap. A staged row still there that the reader may not read
      stays `:unreadable`: whether it exists is the one thing asked with
      authorization off;
    * a golden's value the reader may not see is shown as masked.

  The golden side is compared as the rules read it from the record
  (`"name"` and `"email"`), as it reads now; the score and each rule's
  contribution are as the candidate recorded them.

  ## The digests

  A compared value is named by an HMAC keyed under the golden person's erasure
  scope (`AshEnterprise.Erasure.Crypto.derive_key/2` under its own label), on
  both sides of the pair, so equal compared values show equal digests. Once
  that scope is shredded nobody can recompute one: a compared value on a
  record still there (a staged row with an address of its own) is named
  without a digest, and its step says it cannot be named because its key went
  with the erased golden; it is not reported as erased. A golden the reader
  may not read lends no key: its pair's compared values are named without a
  digest.
  """

  @behaviour AshEnterprise.Provenance.Explainer

  require Ash.Query

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Erasure.{Crypto, Keyring, PersonErasure}
  alias AshEnterprise.Mdm.{ImportBatch, MatchCandidate, MatchRuleSet, StagedRecord}
  alias AshEnterprise.Provenance.Walk
  alias AshMdm.Explain
  alias AshProvenance.Gap

  @label "ash_enterprise/mdm/match_candidate/compared_value/v1"

  @impl true
  def explain(%{resource: MatchCandidate, field: :score, value: value} = subject, ctx) do
    if match?(%Ash.ForbiddenField{}, value), do: :pass, else: {:ok, scored(subject, ctx)}
  end

  def explain(_subject, _ctx), do: :pass

  defp scored(%{record: candidate} = subject, ctx) do
    {golden, person} = golden(candidate.golden_id, ctx)
    {other_golden, _other} = golden(candidate.other_golden_id, ctx)
    {staged, rule_set} = staged_and_rule_set(candidate, golden, ctx)

    links = %{rule_set: rule_set, golden: golden, staged: staged, other_golden: other_golden}

    opts = [base: ctx.base, types: types(subject)] ++ digest(person, ctx)

    case Explain.match(candidate, links, opts) do
      {:ok, explanation} ->
        %{steps: explanation.steps, gaps: explanation.gaps, antecedents: [], correlation_ids: %{}}

      {:error, _reason} ->
        %{
          steps: [],
          gaps: [Gap.new!(kind: :failed, of: subject.address)],
          antecedents: [],
          correlation_ids: %{}
        }
    end
  end

  # -- The records the score read, read as the reader ----------------------

  # A golden as the rules read it: `{link, person}`, where the person is the
  # record read (for its erasure scope) or nil when there is none to read.
  defp golden(nil, _ctx), do: {nil, nil}

  defp golden(id, ctx) do
    query = Ash.Query.filter(Person, id == ^id)

    case Person.read(actor: ctx.actor, tenant: ctx.tenant, query: query) do
      {:ok, [person]} ->
        if erased?(person, ctx),
          do: {{:erased, Walk.receipt(person.erasure_scope_id, ctx)}, person},
          else: {%{"name" => person.name, "email" => shown(person.email)}, person}

      {:ok, []} ->
        {:unreadable, nil}

      {:error, error} ->
        {{:error, error}, nil}
    end
  end

  # Erased by its scope too (`PersonErasure.erased_person?/2`), not only by the
  # address: a merged-away golden whose address the merge released holds none.
  defp erased?(person, ctx), do: PersonErasure.erased_person?(person, ctx.tenant)

  defp shown(email) when is_binary(email) or is_nil(email), do: email
  defp shown(%Ash.ForbiddenField{} = hidden), do: hidden
  defp shown(other), do: to_string(other)

  # Erasing a person deletes the staged rows that carried their address, so a
  # staged row gone beside an erased golden was erased with them, and so was
  # what the score compared: the batch (and its rule set) is out of reach. A
  # staged row the reader may not read reads the same as a gone one, so whether
  # it is still there is asked with authorization off, and only that is asked:
  # still there, it is `:unreadable`, as it was before the erase.
  defp staged_and_rule_set(candidate, golden, ctx) do
    case {golden, staged(candidate.staged_record_id, ctx)} do
      {{:erased, _receipt} = erased, {:unreadable, nil}} ->
        if staged_exists?(candidate.staged_record_id, ctx),
          do: {:unreadable, :unreadable},
          else: {erased, erased}

      {_golden, {staged, staged_record}} ->
        {staged, rule_set(candidate, staged_record, ctx)}
    end
  end

  # Only whether the row exists: nothing of it is read or returned.
  defp staged_exists?(id, ctx) do
    StagedRecord
    |> Ash.Query.filter(id == ^id)
    |> Ash.exists?(tenant: ctx.tenant, authorize?: false)
  end

  defp staged(nil, _ctx), do: {nil, nil}

  defp staged(id, ctx) do
    case StagedRecord.by_id(id, actor: ctx.actor, tenant: ctx.tenant) do
      {:ok, %{mapped: mapped} = staged} when is_map(mapped) and not is_struct(mapped) ->
        {mapped, staged}

      {:ok, _hidden_or_empty} ->
        {:unreadable, nil}

      {:error, error} ->
        {unread(error), nil}
    end
  end

  # The rule set pinned by the batch the staged record came in, while it is
  # still the content the batch pinned.
  defp rule_set(%{staged_record_id: nil}, _staged, _ctx), do: nil
  defp rule_set(_candidate, nil, _ctx), do: :unreadable

  defp rule_set(_candidate, %{batch_id: batch_id}, ctx) do
    opts = [actor: ctx.actor, tenant: ctx.tenant]

    with {:ok, batch} <- ImportBatch.by_id(batch_id, opts),
         id when is_binary(id) <- batch.rule_set_id,
         {:ok, %MatchRuleSet{} = rule_set} <- MatchRuleSet.by_id(id, opts) do
      if rule_set.content_hash == batch.rule_set_content_hash, do: rule_set
    else
      nil -> nil
      {:ok, nil} -> :unreadable
      {:error, error} -> unread(error)
    end
  end

  # Not found and refused read the same: the reader cannot tell them apart.
  defp unread(%Ash.Error.Forbidden{}), do: :unreadable
  defp unread(%Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{} | _]}), do: :unreadable
  defp unread(error), do: {:error, error}

  # -- The digests ---------------------------------------------------------

  defp digest(%{erasure_scope_id: scope_id}, ctx) when is_binary(scope_id) do
    case Keyring.live_key(scope_id) do
      {:ok, data_key} ->
        key = Crypto.derive_key(data_key, @label)

        [
          digest: fn compared ->
            {:ok, %{scope: scope_id, digest: Crypto.keyed_digest(key, encoded(compared))}}
          end
        ]

      {:error, :shredded} ->
        receipt = Walk.receipt(scope_id, ctx)
        [digest: fn _compared -> {:erased, receipt} end]

      {:error, reason} ->
        [digest: fn _compared -> {:error, reason} end]
    end
  end

  defp digest(_no_readable_golden_or_no_scope, _ctx), do: []

  # An `overlap` rule compares a sorted list of items, every other rule a string.
  defp encoded(compared) when is_binary(compared), do: compared
  defp encoded(compared), do: JSON.encode!(compared)

  defp types(subject) do
    [
      candidate: subject.address.type,
      golden: "person",
      staged_record: "staged_record"
    ]
  end
end
