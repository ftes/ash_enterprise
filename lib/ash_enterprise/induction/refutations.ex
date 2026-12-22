defmodule AshEnterprise.Induction.Refutations do
  @moduledoc """
  The host seam over refuted induction candidates (`AshEnterprise.SystemOne.
  InductionRefutation`): record one, and ask a later search to exclude the
  keys already defeated.

  Advisory search hygiene only. A refutation is written by machinery, never
  a person's rejection (ADR 0079 keeps rejection keys person-only), and an
  excluded key suppresses nothing a person sees. A person who wants a refuted
  candidate searched for again asks for it
  (`AshEnterprise.Induction.Rederivation`); the refutation itself stays.
  """

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne

  @doc """
  The candidate's content digest: `sha256:` over the ordered predicate
  triples, the same term a `Space.canonical_key/1` derives. Clause order is
  part of the key — two orderings of the same predicates are two candidates
  in a 3-valued search, since order moves mass between `:out` and `:unknown`.

  A binary that is already a `sha256:` digest passes through unchanged, so a
  stored key and the candidate it came from land on the same key.
  """
  @spec key_for(term()) :: String.t()
  def key_for(key) when is_binary(key) and byte_size(key) == 71 do
    if String.starts_with?(key, "sha256:") do
      key
    else
      hash_term(key)
    end
  end

  def key_for(candidate_predicates), do: hash_term(candidate_predicates)

  defp hash_term(term) do
    "sha256:" <>
      Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(term)), case: :lower)
  end

  @doc """
  Records one refutation: `space`, the candidate (its ordered predicate
  triples) or its precomputed key, the refuting case's reference, and
  optional `:refuting_digest`, `:reason`, `:lineage` and `:tenant`. Returns
  the row. The candidate always passes through `key_for/1`, so both forms
  land on the same key.
  """
  @spec record!(String.t(), term(), term(), keyword()) :: term()
  def record!(space, candidate_or_key, refuting_case_ref, opts \\ []) do
    input = %{
      space: space,
      canonical_key: key_for(candidate_or_key),
      refuting_case_ref: to_string(refuting_case_ref),
      refuting_digest: opts[:refuting_digest],
      reason: opts[:reason],
      lineage: opts[:lineage] || %{}
    }

    SystemOne.record_induction_refutation!(input,
      actor: opts[:actor] || SystemActor.process(),
      tenant: opts[:tenant]
    )
  end

  @doc """
  The set of refuted canonical keys for `space` in `tenant`, deduplicated.
  """
  @spec keys(String.t(), term(), keyword()) :: MapSet.t(String.t())
  def keys(space, tenant, opts \\ []) do
    SystemOne.induction_refutations_for_space!(space,
      actor: opts[:actor] || SystemActor.process(),
      tenant: tenant
    )
    |> MapSet.new(& &1.canonical_key)
  end
end
