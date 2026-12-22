defmodule AshEnterprise.Mdm.ShadowKeys do
  @moduledoc """
  Blocking keys on trial (AST-207). A pair blocking never shortlists can never
  match, and nobody sees it, so nothing says how many matches are missed. These
  keys look wider than blocking does (`AshEnterprise.Mdm.BatchWorker`), on a
  small random share of the imported rows about to become a new golden record.
  Those found go to a steward like any pair drawn for a random check
  (`AshEnterprise.Mdm.Audit`): the row waits, the score is hidden, and a confirm
  merges it. The confirms are matches blocking would have missed.

    * **The draw is by the staged row's id alone**, so the rows checked are a
      uniform sample and a retried job draws the same ones.
    * **Up to five pairs per row**, the most similar names first, ties by id.
      `shadow_keys` names every key that finds each. A key is broad, and no
      ranking by name reliably puts the right person first, so a steward is
      offered several. A confirm ends the others; the row becomes a golden of
      its own once every one is rejected.
    * **Only names the trigram shortlist cannot reach.** A name it can reach and
      left out was cut by its limit, and the keys are not what would fix that.
    * **A large table is still beyond them.** With hundreds of people under one
      key the right one is often not among five, so what `findings/1` counts is
      a floor: matches found show a key is useful, none does not show it is not.
    * **These pairs measure blocking and nothing else.** Their verdicts stay out
      of rule learning and calibration, which are fit on the pairs blocking
      produces.

  A key is measured here before it is used. Turning one on is a person's act,
  in code, once `findings/1` says it finds real matches.

  Keys read the name only: an address is encrypted, and found by exact match
  alone.
  """

  # GAP: blocking keys on trial, their sample and their yield, over a host's
  # blocker (lukegalea/ash_mdm#47)
  require Ash.Query

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Mdm.{Audit, Blocking, MatchCandidate}
  alias AshEnterprise.Platform.SystemActor
  alias AshJudgments.Calibration.Splits

  @salt "ash_enterprise.mdm.shadow_keys.v1"
  @per_10_000 500
  @limit 5

  @descriptions %{
    "surname_initial" => "same last word and same first letter",
    "first_name" => "same first word"
  }

  @doc "The keys on trial, each with what it matches."
  @spec keys() :: %{String.t() => String.t()}
  def keys, do: @descriptions

  @doc """
  The share of rows checked, out of 10,000. A deployment may change it with
  `config :ash_enterprise, #{inspect(__MODULE__)}, per_10_000: 500`.
  """
  @spec per_10_000() :: 0..10_000
  def per_10_000,
    do:
      Keyword.get(Application.get_env(:ash_enterprise, __MODULE__, []), :per_10_000, @per_10_000)

  @doc "Whether this staged row is one of those checked."
  @spec draw?(Ash.Resource.record()) :: boolean()
  def draw?(%{id: id}) when is_binary(id), do: Splits.audit?(id, per_10_000(), salt: @salt)

  @doc """
  The people the keys find for `name` outside `blocked_ids` that the trigram
  shortlist cannot reach, the most similar name first and at most five, each
  with every key that finds them. Read as the system, like blocking.
  """
  @spec find(String.t() | nil, [Ash.UUID.t()], Ash.UUID.t()) ::
          [{Ash.Resource.record(), [String.t()]}]
  def find(name, blocked_ids, tenant) do
    case words(name) do
      [first | _] = words ->
        last = List.last(words)

        found =
          for key <- Enum.sort(Map.keys(@descriptions)),
              person <- matching(key, name, first, last, blocked_ids, tenant),
              do: {person, key}

        rank(found, name, tenant)

      [] ->
        []
    end
  end

  # Each key returns its own five most similar, so a key that finds one of the
  # five kept here returned that person, and none is left off a list.
  defp rank([], _name, _tenant), do: []

  defp rank(found, name, tenant) do
    ids = found |> Enum.map(fn {person, _} -> person.id end) |> Enum.uniq()

    Person
    |> Ash.Query.filter(id in ^ids)
    |> Blocking.by_similarity(name)
    |> Ash.Query.limit(@limit)
    |> Ash.read!(tenant: tenant, actor: SystemActor.system())
    |> Enum.map(fn person ->
      {person, for({%{id: id}, key} <- found, id == person.id, do: key)}
    end)
  end

  # A single word gives no first-and-last to compare.
  defp words(name) when is_binary(name) do
    case name |> String.downcase() |> String.split(~r/[^[:alnum:]]+/u, trim: true) do
      [_, _ | _] = words -> words
      _other -> []
    end
  end

  defp words(_name), do: []

  defp matching("surname_initial", name, first, last, blocked_ids, tenant) do
    people(name, blocked_ids)
    |> Ash.Query.filter(
      fragment("regexp_replace(lower(trim(?)), '^.*[^[:alnum:]]', '') = ?", name, ^last) and
        fragment("left(lower(trim(?)), 1) = ?", name, ^String.first(first))
    )
    |> Ash.read!(tenant: tenant, actor: SystemActor.system())
  end

  defp matching("first_name", name, first, _last, blocked_ids, tenant) do
    people(name, blocked_ids)
    |> Ash.Query.filter(
      fragment("regexp_replace(lower(trim(?)), '[^[:alnum:]].*$', '') = ?", name, ^first)
    )
    |> Ash.read!(tenant: tenant, actor: SystemActor.system())
  end

  defp people(wanted, blocked_ids) do
    wanted = String.trim(wanted)

    Person
    |> Ash.Query.filter(merged != true and id not in ^blocked_ids)
    |> Ash.Query.filter(not fragment("lower(?) % lower(?)", name, ^wanted))
    |> Blocking.by_similarity(wanted)
    |> Ash.Query.limit(@limit)
  end

  @doc """
  What the checked rows showed, per key: for how many a steward has answered,
  for how many the key found the same person, how many still wait, and a 95%
  Wilson interval on the share it found. Counted by row, since a row may offer
  several pairs.
  """
  @spec findings(Ash.UUID.t()) :: %{String.t() => map()}
  def findings(tenant) do
    rows =
      MatchCandidate
      |> Ash.Query.filter(not is_nil(shadow_keys))
      |> Ash.Query.select([:staged_record_id, :shadow_keys, :status])
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> Enum.group_by(& &1.staged_record_id)
      |> Map.values()

    Map.new(Map.keys(@descriptions), fn key ->
      outcomes = Enum.map(rows, &outcome(&1, key))
      matched = Enum.count(outcomes, &(&1 == :matched))
      decided = matched + Enum.count(outcomes, &(&1 == :missed))
      {low, high} = Audit.wilson(matched, decided)

      {key,
       %{
         decided: decided,
         matched: matched,
         waiting: Enum.count(outcomes, &(&1 == :waiting)),
         low: low,
         high: high
       }}
    end)
  end

  # What one row's pairs say about a key: nil when it offered nothing here, or
  # its pairs ended without a steward answering for the row.
  defp outcome(pairs, key) do
    offered = Enum.filter(pairs, &(key in &1.shadow_keys))

    cond do
      offered == [] -> nil
      Enum.any?(offered, &(&1.status == :confirmed)) -> :matched
      Enum.any?(offered, &(&1.status == :pending)) -> :waiting
      # The steward confirmed another key's pair: this key did not find it.
      Enum.any?(pairs, &(&1.status == :confirmed)) -> :missed
      Enum.any?(offered, &(&1.status == :rejected)) -> :missed
      true -> nil
    end
  end
end
