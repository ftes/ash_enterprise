defmodule AshEnterprise.Mdm.ShadowKeys do
  @moduledoc """
  Blocking keys on trial (AST-207). A pair blocking never shortlists can never
  match, and nobody sees it, so nothing says how many matches are missed. These
  keys look wider than blocking does (`AshEnterprise.Mdm.BatchWorker`), on a
  small random share of the imported rows about to become a new golden record.
  What one finds goes to a steward like any pair drawn for a random check
  (`AshEnterprise.Mdm.Audit`): the row waits, the score is hidden, and a confirm
  merges it. The confirms are matches blocking would have missed.

    * **The draw is by the staged row's id alone**, so the rows checked are a
      uniform sample and a retried job draws the same ones.
    * **One pair per row**, the first any key finds that blocking did not.
      `shadow_keys` names every key that finds that person.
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
  alias AshEnterprise.Mdm.{Audit, MatchCandidate}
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
  The first person a key finds for `name` outside `blocked_ids`, with every key
  that finds them, or nil. Read as the system, like blocking.
  """
  @spec find(String.t() | nil, [Ash.UUID.t()], Ash.UUID.t()) ::
          {Ash.Resource.record(), [String.t()]} | nil
  def find(name, blocked_ids, tenant) do
    case words(name) do
      [first | _] = words ->
        pick(
          for key <- Enum.sort(Map.keys(@descriptions)),
              person <- matching(key, first, List.last(words), blocked_ids, tenant),
              do: {person, key}
        )

      [] ->
        nil
    end
  end

  # The lowest id, so a retry picks the same person, with every key that found them.
  defp pick([]), do: nil

  defp pick(found) do
    {person, _key} = Enum.min_by(found, fn {person, _} -> person.id end)
    {person, for({%{id: id}, key} <- found, id == person.id, do: key)}
  end

  # A single word gives no first-and-last to compare.
  defp words(name) when is_binary(name) do
    case name |> String.downcase() |> String.split(~r/[^[:alnum:]]+/u, trim: true) do
      [_, _ | _] = words -> words
      _other -> []
    end
  end

  defp words(_name), do: []

  defp matching("surname_initial", first, last, blocked_ids, tenant) do
    people(tenant, blocked_ids)
    |> Ash.Query.filter(
      fragment("regexp_replace(lower(trim(?)), '^.*[^[:alnum:]]', '') = ?", name, ^last) and
        fragment("left(lower(trim(?)), 1) = ?", name, ^String.first(first))
    )
    |> Ash.read!(tenant: tenant, actor: SystemActor.system())
  end

  defp matching("first_name", first, _last, blocked_ids, tenant) do
    people(tenant, blocked_ids)
    |> Ash.Query.filter(
      fragment("regexp_replace(lower(trim(?)), '[^[:alnum:]].*$', '') = ?", name, ^first)
    )
    |> Ash.read!(tenant: tenant, actor: SystemActor.system())
  end

  defp people(_tenant, blocked_ids) do
    Person
    |> Ash.Query.filter(merged != true and id not in ^blocked_ids)
    |> Ash.Query.sort(id: :asc)
    |> Ash.Query.limit(@limit)
  end

  @doc """
  What the checked pairs showed, per key: how many a steward decided, how many
  were the same person, how many still wait, and a 95% Wilson interval on the
  share that were the same.
  """
  @spec findings(Ash.UUID.t()) :: %{String.t() => map()}
  def findings(tenant) do
    rows =
      MatchCandidate
      |> Ash.Query.filter(not is_nil(shadow_keys))
      |> Ash.Query.select([:shadow_keys, :status])
      |> Ash.read!(tenant: tenant, authorize?: false)

    Map.new(Map.keys(@descriptions), fn key ->
      found = Enum.filter(rows, &(key in &1.shadow_keys))
      decided = Enum.count(found, &(&1.status in [:confirmed, :rejected]))
      matched = Enum.count(found, &(&1.status == :confirmed))
      {low, high} = Audit.wilson(matched, decided)

      {key,
       %{
         decided: decided,
         matched: matched,
         waiting: Enum.count(found, &(&1.status == :pending)),
         low: low,
         high: high
       }}
    end)
  end
end
