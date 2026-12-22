defmodule AshEnterprise.Mdm.Preparations.ReadableGoldens do
  @moduledoc """
  Keeps only the match candidates whose goldens the reader may read: `golden_id`,
  and `other_golden_id` on a golden pair (ADR 0017's existence rule, ADR 0054).

  Candidates are generated as a system actor, so one can name a golden its
  reader may not read; listing it, or explaining its score, would tell them that
  golden exists and which of their values it holds. This is row access, so it is
  a preparation on every read of `AshEnterprise.Mdm.MatchCandidate`, never a
  policy check (a check never queries, and the policies stay a union of grants).

  The filter is an *unrelated* exists over Person, which Ash authorizes with
  Person's primary read and the reader's policies; `exists(golden, ...)` through
  the relationship would join past them. A read with authorization off is the
  machinery's, which reads every candidate, so it is left as it is.
  """

  use Ash.Resource.Preparation

  require Ash.Query

  @impl true
  def prepare(query, _opts, %{authorize?: false}), do: query

  def prepare(query, _opts, _context) do
    Ash.Query.filter(
      query,
      (is_nil(golden_id) or exists(AshEnterprise.Canonical.Person, id == parent(golden_id))) and
        (is_nil(other_golden_id) or
           exists(AshEnterprise.Canonical.Person, id == parent(other_golden_id)))
    )
  end
end
