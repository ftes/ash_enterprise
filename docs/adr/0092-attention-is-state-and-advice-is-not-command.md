# ADR 0092 — Attention is state, advice is not command

- **Status:** accepted (2026-12-06), built in part (2026-12-12): the read model, its list and the badge; see [What is built](#what-is-built)
- **Date:** 2026-12-06
- **Related:** [ADR 0038](0038-models-observe-declarations-decide.md) (models observe, declarations decide),
  [ADR 0039](0039-judgments-are-declared-questions.md) (judgments are declared questions),
  [ADR 0054](0054-mdm-stewardship-is-system-one.md) (MDM stewardship is System One),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (consequential acts are governed invocations)

## Context

Attention today is scattered across `/ui/feedback` kinds, `badge_tones` and `statusBanner`, with no shared model of
what an attention item *is*. OpenBridge's alert concept — alerts as operational state with a lifecycle, not pop-ups
— fits what this host already means elsewhere: an assistant may *ask* for a verdict and the steward confirms
(`effects` with `approval: :confirm`, ADR 0055); unknown is never shown as allowed (ONT-132); blocking conditions
belong in a message bar, never a toast (iX); one element holds high attention per page (Spectrum's attention
hierarchy). OpenBridge's design guideline is Apache-2.0, so the concepts are borrowable now; its code is not
adopted before 2027-05-11 (ADR 0090).

## Decision

- An attention item is a record with a state, never a toast: open, acknowledged, resolved, shelved, blocked, and
  resolved-but-unacknowledged. Lists offer the modes `unacked`, `all`, `shelved`, `blocked`, `rectified`; sort is
  severity, then active before resolved, then unacknowledged first, then newest.
- Severity is `critical | warning | caution`, with one ordered priority list. A counter badge takes the worst open
  severity (PROD-38's queue badge).
- One urgency-animation table for the whole app (fast 400/400, slow 1200/400, very slow 2800/400 ms), synchronized
  to document time; resolved items barely move; caution never flashes.
- Unknown is never shown as allowed: `not_replayed`, `insufficient`, `unreachable` and an unreviewed judgment are
  attention items in the `blocked` state, never a pass (AEG-95, ONT-132).
- Advice is a recommendation beside the current value; it is never a button and never writes (ADR 0038). Setpoint
  is the commanded value. The host already means this: an assistant may *ask* for a verdict (`effects`,
  `approval: :confirm`, ADR 0055) and the steward confirms; a preview or a simulation is advice in the evidence
  column, labelled as simulated (ONT-140, ONT-103).
- Blocking conditions go to a modal or a banner, never a toast (iX). One high-attention element per page (Spectrum).
- Palette choice is the reader's: a day palette, a neutral dark palette, and later an ambient-night palette
  (OpenBridge's day / dusk / night); text roles must measure AA in each palette before it ships.
- The vocabulary maps onto what exists: `badge_tones`, `statusBanner`, `/ui/feedback` kinds. New tokens and a flash
  tempo are not built here.

## Does it consume ActorContext?

No. Attention counts are actor-scoped reads and stay so.

## What is built

*Added 2026-12-12.* `AshEnterprise.Attention` is a read model. An item is computed, when it is asked for, from the
record that has the state, and nothing is stored: an approval, a question, a process task, an outcome nobody could
tell, an agent run that stands still, a compliance finding. `/app/attention` lists them in the modes above, and the
context band on every page carries the badge.

- **The state comes from the record.** A claimed task is acknowledged. A finding resolved in the last seven days is
  resolved but unacknowledged (`rectified`). An agent run a person paused is `shelved`
  ([ADR 0056](0056-the-ash-agent-package.md#amendment-2026-12-12--a-person-may-hold-a-run-and-comment-on-it)). An
  item has no acknowledgement or shelving of its own yet.
- **Unknown is said, per source.** A source that cannot be read becomes an item, blocked and critical, in each mode
  it has a part in. The badge then says that not everything could be read, or that the answer is not known. A
  severity or a state a source has that this does not know reads as critical and as blocked. A refused read is an
  error and not an empty list.
- **A source behind a door is silent to whom the door refuses.** A compliance finding's own policy says whose
  it is and not who may look ([ADR 0035](0035-compliance-is-projected-from-events.md), amended 2026-12-13), so the door
  is asked first, and the read names the tenant.
- **A bound, and it is stated.** Each source gives its 100 worst, sorted in the database; one that had more adds an
  item that says so, and the badge says "more than". The order is total: after newest comes the item's id.
- **A run that waits on its own tool calls is not an item.** It goes on by itself, and the approval or the question
  such a call waits on is an item already. One cause, one item.
- **The badge is as old as its page.** It is read once, beside the page, and says when.

### What waits for a decision

*Added 2026-12-14.* A proposal is not attention: it can wait, and nothing is wrong while it does. Had proposals been
items, the badge of everybody who may read one would be on for as long as one waits, and a badge that is always on
says nothing. So `AshEnterprise.Attention.Proposal` is a second read beside the items, in the same domain and by the
same rules: computed and never stored, read as the reader, silent where they are refused, a row that says so where a
place cannot be read, and a stated bound. `/app/approvals` shows it under the tasks, behind the `ont_proposals` flag.

- **It decides nothing.** A row links to the page where its record is decided. Who may decide is read from the grants
  the reader came with, and the record's own policy has the last word.
- **Out of date is said where it can be known from what was read**: the rules, the gate, the table or the fields a
  proposal was made against are not the present ones. A base the reader may not read is not known, and never up to
  date. An approval and a match are checked when they are decided, and the row says that.
- **What a decision would do is on the page that decides it**, because it takes a read for each record.
- **What waits has one definition.** `AshEnterprise.SystemOne.ReviewQueue` answers for the kinds it has.

Not built: the urgency-animation table (nothing flashes), the palettes, acknowledging or shelving an item, and moving
`/ui/feedback` call sites to records. `not_replayed`, `unreachable` and an unreviewed judgment have no source here yet;
the rule that maps them is in place and tested.

## Consequences

Every surface that shows a problem shows it the same way: a record with a state the reader can act on
(acknowledge, shelve), not a message that vanishes. "Why is this badge red" has one answer — the worst open
severity — instead of per-surface counting rules. The flash tempo becomes a system-wide constant, so a page with
three active alerts does not strobe. The cost: existing feedback call sites migrate from fire-and-forget to
records, surface by surface, when this is built.

## Reversal

The concept layers onto what exists: `/ui/feedback` kinds keep working, and a surface that never adopts attention
records is merely less consistent. Reversal is to stop declaring attention items; nothing in the catalog requires
them, so no host code changes.
