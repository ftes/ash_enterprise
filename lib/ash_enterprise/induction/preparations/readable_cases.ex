defmodule AshEnterprise.Induction.Preparations.ReadableCases do
  @moduledoc """
  Keeps only the verdicts about a walk and a case the reader may read.

  A verdict names both, so listing or counting one would tell a person of a case they cannot
  read. This is row access, so it is a preparation on every read of
  `AshEnterprise.Induction.Verdict` and never a policy check (a check never queries, and the
  policies stay a union of grants). The same is done for match candidates
  (`AshEnterprise.Mdm.Preparations.ReadableGoldens`): an *unrelated* exists is authorized with
  the other resource's primary read and the reader's policies.

  A read with authorization off is the machinery's, and is left as it is.
  """

  use Ash.Resource.Preparation

  require Ash.Query

  alias AshEnterprise.Mdm.MatchCandidate
  alias AshEnterprise.SystemOne.{GateCallOutcome, InductionCheckpoint, LawDetectorOutcome}

  @impl true
  def prepare(query, _opts, %{authorize?: false}), do: query

  def prepare(query, _opts, _context) do
    Ash.Query.filter(
      query,
      exists(InductionCheckpoint, space == parent(space) and run_ref == parent(run_ref)) and
        ((space == "laws" and exists(LawDetectorOutcome, id == parent(case_ref))) or
           (space == "gate" and exists(GateCallOutcome, id == parent(case_ref))) or
           (space == "match_rules" and exists(MatchCandidate, id == parent(case_ref))))
    )
  end
end
