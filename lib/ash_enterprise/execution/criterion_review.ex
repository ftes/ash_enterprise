defmodule AshEnterprise.Execution.CriterionReview do
  @moduledoc """
  A person's review of one acceptance criterion of a mission (ADR 0099): the
  `AshAgent.Mission.CriterionReview` fragment on the platform base, in table
  `exec_criterion_reviews`. A criterion is **accepted**, where its check found it met or
  proposes it and a person confirms it, or **waived** with a written reason, where it is not
  known. The rules are `AshAgent.Mission.Review`'s:

    * accept only `met` and `review`; an accepted `review` counts as met;
    * waive only `unknown` and `stale`, with a reason; a waived criterion counts as waived,
      never as met; `not_met` is never waived;
    * only a person, never the one who approved the mission, once per criterion while the
      review holds;
    * a review binds the mission's criteria lock, the criterion's version and the judged run,
      and lapses, counting for nothing, when any of them changes.

  ## What this resource adds

    * **The right to review** is the grant union's: `create` on this resource
      (`AshEnterprise.Security.Privilege`, held at `:global` by Administrators). `review` is
      `human_only` (ADR 0059).
    * **Separation of duties.** The person who approved the mission may not review it. That is
      refused in the action (`AshEnterprise.Execution.Missions.Changes.Review`), not by a
      policy: a policy check never queries, and who approved is on the mission row.
    * **What is reviewed** is what the reviewer reads of the criterion
      (`AshEnterprise.Execution.Missions.Board`), stamped on the row with the run it was read
      from, after the mission is locked.

  Append-only and audited: there is no update or destroy. A review made in error lapses with
  the next judged run, or when the criteria change.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:review],
    fragments: [AshAgent.Mission.CriterionReview]

  postgres do
    table "exec_criterion_reviews"
    repo AshEnterprise.Repo

    references do
      reference :mission, on_delete: :delete
    end

    custom_indexes do
      index [:mission_id, :criterion]
    end
  end

  changes do
    change AshEnterprise.Execution.Missions.Changes.Review, on: [:create]
  end

  relationships do
    belongs_to :mission, AshEnterprise.Execution.Mission do
      public? true
      define_attribute? false
      description "The mission whose criterion is reviewed."
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    # Written by a person, who may name one.
    transform(:reason, :replace, value: "SYNTHETIC: a reason")
    transform(:reviewed_by, :replace, value: "{}")
  end
end
