# ADR 0099 — A person reviews a mission's criterion, never one they approved, and a waiver is never met

- **Status:** accepted (2026-12-16)
- **Date:** 2026-12-16
- **Related:** [ADR 0052](0052-self-service-actions.md) (self-service actions), [ADR 0059](0059-version-number-is-an-optimistic-lock.md)
  (human-only actions), [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0089](0089-missions-goal-bound-agent-work.md) (missions: goal-bound agent work)

## Context

A mission's criteria are judged on its newest run (ADR 0089). Some come out proposed, not met: a judged
criterion waits for a person (`review`). Others come out not known: the run had no verdict, the check did not
settle it, or it was taken on other criteria (`unknown`, `stale`). The mission page showed them and nothing
could be done about them. A person who knows the criterion holds had no way to say so, and one who accepts that
it cannot be known had no way to record why.

Release certification already answers the same question for its own criteria (`AshAcceptance.Certification`):
a QA person may waive an `insufficient` criterion, never a `not_met` one, with a written reason, and the waiver
is a record of its own.

## Decision

1. **Two decisions, each a record.** A person *accepts* a criterion or *waives* it with a written reason. Each is
   an `AshEnterprise.Execution.CriterionReview` row, audited and append-only.

2. **The rules are the package's, and restrictive.** `AshAgent.Mission.Review` holds them as pure functions, and
   `AshAgent.Mission.CriterionReview` the record's shape:

   - **Accept** only `met` and `review`. An accepted `review` counts as met. Accept is refused on `unknown`,
     `stale` (which is a kind of unknown), `not_met` and `retired`.
   - **Waive** only `unknown` and `stale`, and only with a written reason. A waived criterion counts as
     *waived*, never as met, so a mission with one is never all met. `not_met` can never be waived; `review` is
     accepted, not waived; `met` has nothing to waive.
   - **Once.** A criterion has at most one review that holds.
   - **A review lapses** when the mission's `criteria_lock` changes, when the criterion's version changes, or
     when a later run is judged. A review binds all three when it is written. A lapsed review is shown as out of
     date and counts for nothing. While the newest run has no verdict, the reviews made on the run before it
     stand.

3. **What is reviewed is what the reviewer reads.** The host's change
   (`AshEnterprise.Execution.Missions.Changes.Review`) locks the mission, reads the criterion as the reviewer
   reads it (`Missions.Board`), checks the review against that outcome, and stamps the outcome, the lock, the
   version, the judged run and the reviewer on the row. A criterion whose evidence is hidden from the reviewer
   is unknown to them, so they may waive it but not accept it.

4. **The right to review is a grant.** It is `create` on `CriterionReview`, held through the grant union like
   any other privilege (Administrators hold it at `:global`; any role may be given it). `review` is
   `human_only` (ADR 0059). No new policy, no `forbid_if`, and no check that queries: the page decides whether
   to offer a review from the grants already in the actor context.

5. **Separation of duties is in the action.** The person who approved the mission may not review its criteria.
   Who approved is on the mission row, and a policy check never queries, so the action refuses it
   (`AshAgent.Mission.Review.check/4`), and the page does not offer that person the buttons. The page only
   offers; the action decides.

6. **Counts keep the outcomes apart.** `Missions.Reading` counts met (accepted reviews included), not met,
   waived, to review, out of date and not known separately, and `Missions.Words` says each.

7. **Who may read a review** is whoever may read its mission: the reviews are part of the mission's account. The
   reviewer is named only as far as the reader may read that person.

## Placement (ADR 0070)

The rules and the record's shape are general and have no product noun, so they are in `ash_agent`, beside the
mission fragment. The host has what is its own: the row on its platform base, the right, the reading the
outcome is taken from, the counts and the page. This follows the certification split, where
`AshAcceptance.Certification.check_waiver/3` is the package's rule and the waiver row is the host's.

## Consequences

- A mission can be shown as met where a person accepted what its check proposed, and as waived, never met,
  where a person accepted that a criterion cannot be known.
- A review is never stale silently: the next judged run or a change of the criteria puts it out of date on the
  page, and it must be made again.
- A review made in error is not deleted. It lapses with the next judged run or change of the criteria.
