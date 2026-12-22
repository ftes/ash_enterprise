defmodule AshEnterprise.Induction.Mining do
  @moduledoc """
  Library learning's first instance (the synthesis plan §7, Mechanism 1;
  the plan's ticket 6): a bounded proposer over a recorded solution corpus,
  never a live scan.

  The corpus is the mapping-operator choices of this tenant's **validated
  or active** mappings — configuration that passed the validator, or that a
  person activated. Drafts and retired versions are never mined, so a prior
  can only come from configuration the tenant's own process accepted.

  `load/2` is the gate: no solution rows, no mining (`:corpus_empty`), and
  the search runs on the exhaustive closed grid alone. A non-empty corpus
  returns the operators ordered by how often the tenant's solutions used
  them, plus a digest that travels onto anything they trained (the filed
  proposal's `raw["mining"]["corpus_digest"]`).

  What it buys: `AshEnterprise.Induction.MappingOps.propose_field_op/2`
  with `mining:` evaluates the mined operators first and stops when one is
  an exact fit, instead of evaluating the whole grid; a miss falls back to
  the exhaustive search, so a prior can cost at most its own size in
  evaluations and never changes the answer the grid would give.

  Nothing mined is trusted: every prior is a candidate in the same closed
  vocabulary, refused by `Space.valid?/2` if an older corpus names an
  operator this release does not ship, and verified by the IR's own
  evaluator like every other candidate.
  """

  require Ash.Query

  alias AshEnterprise.Mdm.Mapping

  @statuses [:validated, :active]

  @doc """
  Builds the mining corpus for `tenant`: `{:ok, %{prior: [{op, args}],
  counts: %{{op, args} => n}, digest: "sha256:…", mappings: n}}` or
  `{:error, :corpus_empty}` when no validated or active mapping exists.

  Opts: `:statuses` (default `[:validated, :active]`), `:authorize?`
  (default `false`; machinery reads).
  """
  @spec load(term(), keyword()) :: {:ok, map()} | {:error, :corpus_empty}
  def load(tenant, opts \\ []) do
    statuses = Keyword.get(opts, :statuses, @statuses)

    mappings =
      Mapping
      |> Ash.Query.filter(status in ^statuses)
      |> Ash.Query.select([:field_rules])
      |> Ash.read!(tenant: tenant, authorize?: Keyword.get(opts, :authorize?, false))

    ranked =
      mappings
      |> Enum.flat_map(&rules/1)
      |> Enum.frequencies()
      |> Enum.sort_by(fn {{op, args}, n} -> {-n, op, Jason.encode!(args)} end)

    if ranked == [] do
      {:error, :corpus_empty}
    else
      {:ok,
       %{
         prior: Enum.map(ranked, &elem(&1, 0)),
         counts: Map.new(ranked),
         digest: digest(ranked),
         mappings: length(mappings)
       }}
    end
  end

  defp rules(%{field_rules: rules}) when is_list(rules) do
    Enum.flat_map(rules, fn
      %{"op" => op} = rule when is_binary(op) -> [{op, rule["args"] || %{}}]
      _ -> []
    end)
  end

  defp rules(_other), do: []

  defp digest(ranked) do
    canonical =
      Enum.map(ranked, fn {{op, args}, n} -> %{"op" => op, "args" => args, "n" => n} end)

    "sha256:" <>
      Base.encode16(:crypto.hash(:sha256, Jason.encode!(canonical)), case: :lower)
  end
end
