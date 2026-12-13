defmodule AshEnterprise.Induction.Rederivation do
  @moduledoc """
  A person's deliberate new search for one refuted candidate (ADR 0096).

  A recorded refutation keeps a candidate from being filed again by the nightly search. A
  person who thinks the refutation no longer holds, because the corpus grew or the refuting
  case was wrong, can have that one candidate searched for again: `rederive` records who
  asked, for which candidate and from which walk, and starts the search in a job
  (`AshEnterprise.Induction.RederiveWorker`).

    * The search is the reviewed walk's again, with its seed, over the corpus as it is now. It
      is a walk like any other, under `run_ref`, and can be reviewed as one.
    * Only this candidate's refutations are set aside, and only for this search. They are
      neither changed nor removed, and the next nightly search applies them again.
    * When the search finds the candidate again, and it clears the bar every proposal clears,
      it is filed as a proposal. A person confirms or rejects it, as any other. A candidate a
      person rejected is not filed: that memory is not this one's to set aside (ADR 0079).

  The row is written once. How the search went is on its walk and on the proposal, and not
  here.

  ## Who may

  Opening a walk is what it does, so it asks the grant for that: whoever may create an
  `AshEnterprise.SystemOne.InductionCheckpoint` may rederive, and whoever may read those may
  read these. A role can also be granted this resource by itself. The person must be able to read the reviewed walk whole. It is a person's act
  (`human_only`, `AshEnterprise.Execution.Changes.ByAPerson`): machinery that set its own
  memory aside would have none.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:rederive],
    extra_grants: [
      {AshPlatform.Security.Checks.RoleGrant, as: AshEnterprise.SystemOne.InductionCheckpoint}
    ]

  postgres do
    table "induction_rederivations"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:candidate_key]
    end
  end

  actions do
    defaults [:read]

    create :rederive do
      description "Search again for one refuted candidate, with its refutations set aside."
      accept [:space, :reviewed_run_ref, :candidate_key]

      change set_attribute(:owner_id, actor(:id))

      change {AshEnterprise.Induction.Changes.ReviewedSubject,
              walk: :reviewed_run_ref, refuted?: true}

      change {AshEnterprise.Execution.Changes.ByAPerson, act: "search again for a candidate"}
      change AshEnterprise.Induction.Changes.StartRederivation
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :space, :string do
      allow_nil? false
      public? true
      description "The search space, e.g. \"laws\"."
    end

    attribute :reviewed_run_ref, :string do
      allow_nil? false
      public? true
      description "The walk the candidate was reviewed on, whose search is run again."
    end

    attribute :candidate_key, :string do
      allow_nil? false
      public? true
      description "The candidate's content digest."
    end
  end

  calculations do
    calculate :run_ref, :string, expr("rederive-" <> type(id, :string)) do
      public? true
      description "The walk of the new search."
    end
  end
end
