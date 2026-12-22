defmodule AshEnterprise.Induction.Review do
  @moduledoc """
  What a person is owed about an induction run: the counterexamples it
  recorded, and the questions the interview already asks (the synthesis
  plan's S1; ADR 0096).

  Advisory review metadata only — nothing here writes and nothing here
  gates an outcome. Two reads:

  * `refutations/3` groups the machinery-recorded refutations by canonical
    key, so a reviewer sees which alternative explanations the recorded
    examples already defeated before the filed winner is considered.
  * `route_questions/2` is the only civilised route from "the search cannot
    decide this" to "ask a person": it intersects the disputed predicate
    names with the questions the interviewed person's own blocked runs are
    already asking. The interview's questions are *computed* from blocked
    runs (`AshEnterprise.Documents.PaperQuestion`) — nobody designs them —
    so a disputed predicate no blocked run asks comes back under
    `:unasked` and is never injected into an interview (S1's kill
    criterion).
  """

  require Ash.Query

  alias AshEnterprise.Documents.PaperQuestion
  alias AshEnterprise.SystemOne.InductionRefutation

  @doc """
  The refutations recorded for `space` in `tenant`, one entry per defeated
  candidate:

      %{key: "sha256:…", cases: ["out-3", …], reasons: ["…"], count: n}

  Sorted most-refuted first, then key. Digests and case references only —
  the rows never carry record values.
  """
  @spec refutations(String.t(), term(), keyword()) :: [map()]
  def refutations(space, tenant, opts \\ []) do
    InductionRefutation
    |> Ash.Query.filter(space == ^space)
    |> Ash.Query.sort(inserted_at: :asc)
    |> Ash.read!(tenant: tenant, authorize?: Keyword.get(opts, :authorize?, false))
    |> Enum.group_by(& &1.canonical_key)
    |> Enum.map(fn {key, rows} ->
      %{
        key: key,
        cases: rows |> Enum.map(& &1.refuting_case_ref) |> Enum.uniq(),
        reasons: rows |> Enum.map(& &1.reason) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
        count: length(rows)
      }
    end)
    |> Enum.sort_by(&{-&1.count, &1.key})
  end

  @doc """
  Routes disputed predicate names to the interview's own declared
  questions (ADR 0076).

  The questions are the actor's open `PaperQuestion` rows, computed from
  their blocked runs; this keeps only those whose predicate is one of the
  disputed names and reports the rest as `:unasked`. Nothing is created,
  no question is reworded, and an undeclared predicate cannot reach an
  interview through this function.

  Returns `%{asked: [%PaperQuestion{}], unasked: [name, …]}` with `unasked`
  sorted.
  """
  @spec route_questions([atom() | String.t()], keyword()) :: %{
          asked: list(),
          unasked: [String.t()]
        }
  def route_questions(predicate_names, opts) do
    actor = Keyword.fetch!(opts, :actor)

    names =
      predicate_names
      |> Enum.map(&to_string/1)
      |> Enum.uniq()

    open =
      PaperQuestion
      |> Ash.Query.for_read(:open)
      |> Ash.read!(actor: actor)

    questions = Enum.filter(open, &(&1.predicate in names))
    asked = MapSet.new(questions, & &1.predicate)

    %{asked: questions, unasked: Enum.reject(names, &MapSet.member?(asked, &1))}
  end
end
