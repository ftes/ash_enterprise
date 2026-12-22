defmodule AshEnterprise.Induction.RulesSeparator do
  @moduledoc """
  Phase 0 of the induction programme (ADR 0096): a Bongard-style separator
  search over `ash_rules` cohorts, purely advisory and purely read-only.

  Given an in-group, an out-group and admitted facts (`AshRules.Facts` or raw
  triples validated against the bundle's own fact schema), it searches the
  conjunctions of up to `:max_predicates` `:has`/`:neg` probes that put the
  in-group in `in` and the out-group in `out` — with `AshRules`' exact
  three-valued semantics: strict `===` equality, absence resolved by the
  schema's `missing` declaration, clause-order short-circuiting. Every
  returned separator is compiled back into `AshRules.Ir.Predicate`s and
  validated by `AshRules.Evaluator.Set.compile/2`, so what a caller sees is
  what the set evaluator would run; anything uncompilable is dropped and
  counted, never silently widened. `verify_parity/5` lets callers (and the
  ledger tests) prove the kernel's bitset counts equal the evaluator's own
  partition.

  The kernel proposes; it never decides. This module reads nothing but its
  arguments, writes nothing, and mutates no bundle, revision, finding or
  evaluation. Its posterior is `calibrated?: false` — advisory ordering,
  never a probability. A proposal that becomes a rule is a person's act
  through the ordinary ADR 0079 machinery; nothing here adopts anything.
  """

  alias AshEnterprise.Induction.Refutations
  alias AshInduction.Bongard
  alias AshInduction.Bongard.Separator
  alias AshRules.Evaluator.Set
  alias AshRules.Facts
  alias AshRules.Ir
  alias AshRules.Ir.FactSchema
  alias AshRules.Ir.Predicate
  alias AshRules.Ir.Var

  # Every separator ranges over the designated subject variable.
  @subject_var :subject

  @bongard_opts [
    :max_predicates,
    :top_k,
    :fn_weight,
    :fp_weight,
    :unknown_weight,
    :predicate_cost,
    :temperature,
    :dummy_score
  ]

  @doc """
  Searches for the predicates that separate the cohorts.

  `schema_or_bundle` is a `AshRules.Ir.FactSchema` or `AshRules.Ir.Bundle`;
  `facts_or_triples` is a prepared `AshRules.Facts` struct or raw triples
  (validated against the fact schema first, like every evaluator). Cohorts
  are collections of subject terms, disjoint, both non-empty.

  `except_keys:` takes refuted canonical keys (`AshEnterprise.Induction.
  Refutations.key_for/1`); separators with those keys are dropped from the
  result and counted in `stats[:excepted]`. Advisory suppression only: the
  search itself still saw them, and the posterior is computed over the
  unfiltered ranking.

  Returns `{:ok, %{separators: separators, posterior: posterior, stats:
  stats, advisory?: true}}` where each separator carries the IR predicates,
  the compiled `AshRules.Evaluator.Set` plan, and the kernel's own counts; or
  `{:error, term}`.
  """
  @spec explain_cohort(
          Ir.Bundle.t() | FactSchema.t(),
          Facts.t() | [Facts.triple()],
          Enum.t(),
          Enum.t(),
          keyword()
        ) ::
          {:ok,
           %{
             separators: [map()],
             posterior: AshInduction.Posterior.t(),
             stats: map(),
             advisory?: true
           }}
          | {:error, term()}
  def explain_cohort(
        schema_or_bundle,
        facts_or_triples,
        ingroup_subjects,
        outgroup_subjects,
        opts \\ []
      ) do
    with {:ok, schema} <- fact_schema(schema_or_bundle),
         {:ok, triples} <- prepared_triples(schema_or_bundle, facts_or_triples) do
      run_separator_search(
        schema_or_bundle,
        schema,
        triples,
        ingroup_subjects,
        outgroup_subjects,
        opts
      )
    end
  end

  defp run_separator_search(
         schema_or_bundle,
         schema,
         triples,
         ingroup_subjects,
         outgroup_subjects,
         opts
       ) do
    bongard_opts = Keyword.take(opts, @bongard_opts)

    except_keys =
      opts |> Keyword.get(:except_keys, []) |> Enum.to_list() |> MapSet.new()

    with {:ok, %{separators: separators, posterior: posterior, stats: stats}} <-
           Bongard.separate(
             ingroup_subjects,
             outgroup_subjects,
             triples,
             plain_schema(schema),
             bongard_opts
           ) do
      {compiled, dropped} = compile_separators(schema_or_bundle, separators)

      {banned, kept} =
        Enum.split_with(compiled, fn sep ->
          MapSet.member?(except_keys, Refutations.key_for(sep.separator.predicates))
        end)

      {:ok,
       %{
         separators: kept,
         posterior: posterior,
         stats: stats |> Map.put(:uncompilable, dropped) |> Map.put(:excepted, length(banned)),
         advisory?: true
       }}
    end
  end

  @doc """
  Runs `AshRules.Evaluator.Set.membership/4` for `ir_predicates` over the
  facts and counts the partition against the two cohorts, so callers and the
  ledger tests can assert the kernel's bitset counts equal the evaluator's
  own answer. `{:error, term}` passes through.
  """
  @spec verify_parity(
          Ir.Bundle.t() | FactSchema.t(),
          [Predicate.t()],
          Facts.t() | [Facts.triple()],
          Enum.t(),
          Enum.t()
        ) ::
          {:ok, %{membership: Set.Membership.t(), counts: map()}} | {:error, term()}
  def verify_parity(schema_or_bundle, ir_predicates, facts_or_triples, ingroup, outgroup) do
    with {:ok, membership} <-
           Set.membership(schema_or_bundle, ir_predicates, facts_source(facts_or_triples), []) do
      counts = %{
        ingroup: %{
          in: Enum.count(ingroup, &(&1 in membership.in)),
          out: Enum.count(ingroup, &(&1 in membership.out)),
          unknown: Enum.count(ingroup, &(&1 in membership.unknown))
        },
        outgroup: %{
          in: Enum.count(outgroup, &(&1 in membership.in)),
          out: Enum.count(outgroup, &(&1 in membership.out)),
          unknown: Enum.count(outgroup, &(&1 in membership.unknown))
        }
      }

      {:ok, %{membership: membership, counts: counts}}
    end
  end

  defp fact_schema(%Ir.Bundle{fact_schema: schema}), do: {:ok, schema}
  defp fact_schema(%FactSchema{} = schema), do: {:ok, schema}
  defp fact_schema(other), do: {:error, {:not_a_fact_schema, other}}

  defp prepared_triples(_schema_or_bundle, %Facts{} = memory),
    do: {:ok, MapSet.to_list(memory.triples)}

  defp prepared_triples(schema_or_bundle, triples) when is_list(triples) do
    with {:ok, memory} <- Facts.prepare(schema_or_bundle, triples),
         do: {:ok, MapSet.to_list(memory.triples)}
  end

  defp prepared_triples(_schema_or_bundle, other), do: {:error, {:not_facts, other}}

  defp facts_source(%Facts{} = memory), do: memory
  defp facts_source(triples) when is_list(triples), do: triples

  defp plain_schema(%FactSchema{facts: facts}) do
    Map.new(facts, fn fact -> {fact.name, %{missing: fact.missing}} end)
  end

  defp compile_separators(schema_or_bundle, separators) do
    Enum.map_reduce(separators, 0, fn %Separator{} = separator, dropped ->
      predicates =
        Enum.map(separator.predicates, fn {op, name, value} ->
          Predicate.new(op, Var.new(@subject_var), name, value)
        end)

      case Set.compile(schema_or_bundle, predicates) do
        {:ok, plan} ->
          {%{predicates: predicates, set_plan: plan, separator: separator}, dropped}

        {:error, _reason} ->
          {nil, dropped + 1}
      end
    end)
    |> then(fn {compiled, dropped} -> {Enum.reject(compiled, &is_nil/1), dropped} end)
  end
end
