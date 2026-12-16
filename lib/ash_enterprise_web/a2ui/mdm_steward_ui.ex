defmodule AshEnterpriseWeb.A2ui.MdmStewardUI do
  @moduledoc """
  The steward's queue (ADR 0054, MDM-4): review-banded match candidates
  awaiting a person's decision, oldest first, each with the staged-vs-golden
  side-by-side and the matcher's per-rule explanation.

  * **Confirm match** merges the staged record into the golden record.
  * **Reject match** leaves the staged record a record of its own (a merge
    is decided one pair at a time, never in bulk).
  * **Mark unsure** records the verdict and keeps the candidate open for a
    senior steward.

  Each button is shown only while the candidate is pending, and runs the
  candidate's person-gated update (`:confirm`, `:reject`, `:escalate`,
  labelled) as the clicking person (`AshEnterprise.Mdm.MatchCandidate`).
  Where the candidate has a steward-decision task, the verdict completes it
  as the person in the same transaction, so a verdict on someone else's task
  is refused. The diff is calculations on the
  candidate read under the reader's policies: a steward who may not read a
  staged row sees that side empty. The queue lists no candidate whose golden
  the reader may not read (Person is owner-only), so it never discloses that
  such a golden exists, and Confirm match refuses one opened by id. There
  is no second security model and no unauthorized read.

  The surface is a review work surface (ADR 0091): the queue, the pair and
  the evidence sit side by side as three declared columns of the `layout`.
  The queue is a compact table (`display :compact`): judged against the
  window, it keeps one-line rows, the leading columns that fit, and Select
  beside More actions in its column.
  The middle column holds the staged-vs-golden pair; the evidence column
  holds the matcher's per-rule explanation, the batch and review links, and
  the model's second opinion on the pair, when one was asked
  (`AshEnterprise.Mdm.SecondOpinion`): read from the candidate's own stamp,
  labelled uncalibrated until its band table is certified, and never a
  button. It decides nothing here; the steward does.

  A pair drawn at random for a check of the band table
  (`AshEnterprise.Mdm.Audit`) waits here like any other, with its score and
  that score's receipt hidden, no second opinion, and a line saying it was
  picked at random.

  Behind the `ont_steward_why` flag (with the Why page's own `ont_why`), the
  score has a button that opens why the pair matched (ADR 0078), read as the
  steward, with each compared value named by a keyed digest and never shown. It
  opens over the page and not as a pane of the layout: a pane is there for
  everyone, and without the flag it would ask for a choice nothing offers.

  Served at `/app/mdm`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Mdm.MatchCandidate
    surface_id "mdm_steward"
    title "Steward queue"
    record_label "match candidate"

    context :candidate do
      resource AshEnterprise.Mdm.MatchCandidate
      record_name :staged_label
      picker false
    end

    context :receipt do
      resource AshA2ui.Receipt.Address
      picker false
    end

    query :queue do
      sortable [:created_on, :shown_score]
      default_sort created_on: :asc
      page_size 25
      max_page_size 50
    end

    component :table do
      # A narrow column beside its record: the grid stays a grid (ADR 0091,
      # display :compact) — one-line rows, the leading columns that fit. The
      # name keeps 10rem, which leaves room for one or two more at most, so the
      # score comes first: it is short, and its receipt opens from here. The
      # evidence column names and links the golden record.
      display :compact
      fields [:staged_label, :shown_score, :golden_label, :waiting_since]
      read_action :review_queue
      query :queue
      # Bulk removed so the queue renders the table contract's dataGrid: a
      # bulk table draws the basic composition today, which is what made
      # this surface read as scattered buttons. A merge is decided one pair
      # at a time; when bulk meets the dataGrid upstream (A2UI-25), a bulk
      # reject can return to this queue.
      row_actions [:confirm, :reject, :escalate]
      select_context :candidate

      row_layout do
        title :staged_label
        meta [:shown_score, :golden_label, :waiting_since]
        columns 2
      end
    end

    component :detail, :pair do
      context :candidate
      no_record_text "Choose a candidate to see the pair here."

      fields [
        :staged_name,
        :golden_name,
        :name_survivor,
        :staged_email,
        :golden_email,
        :email_survivor,
        :shown_score
      ]
    end

    component :detail, :evidence do
      context :candidate
      no_record_text "Choose a candidate to see why it matched."
      fields [:audit_text, :explanation_text, :golden_label, :staged_batch_label, :review_stage]
    end

    component :detail, :second_opinion do
      context :candidate
      no_record_text "Choose a candidate to see the model's second opinion."
      fields [:second_opinion_text]
    end

    component :receipt, :provenance do
      label "Where this came from"
      context :receipt
      source AshEnterprise.Provenance.ReceiptSource
    end

    # The queue is a core table on purpose: a bulk table draws the basic
    # composition (the admin catalog upgrades core tables only), which is
    # what made this surface read as scattered buttons. Bulk reject left
    # with that trade; when bulk meets the dataGrid upstream (A2UI-25's
    # follow-up), it can return to this queue.
    layout :review do
      column :queue, weight: 3, min: 280, components: [:table], contexts: [:candidate]
      column :record, weight: 2, expanded: true, components: [:pair], label: "The pair"

      column :evidence,
        weight: 1,
        min: 280,
        collapse: true,
        components: [:evidence, :second_opinion],
        label: "Evidence"
    end

    # The verdicts themselves, labelled for the steward: no wrapper actions.
    action :confirm do
      label "Confirm match"
      visible_when status: :pending
    end

    action :reject do
      label "Reject match"
      tone :danger
      visible_when status: :pending
    end

    action :escalate do
      label "Mark unsure"
      visible_when status: :pending
    end

    field :staged_label do
      label "Staged record"
    end

    # Through the `golden` relationship, loaded under the reader's policies:
    # a golden they may not read yields no id, so no link.
    field :golden_label do
      label "Possible duplicate of"
      link {:mdm_golden, [:golden, :id]}
    end

    # A staged row has no surface of its own; its home is its import batch,
    # whose detail lists the batch's staged rows.
    field :staged_batch_label do
      label "Staged in"
      link {:mdm_batches, [:staged_record, :batch_id]}
    end

    # The candidate's steward-review run on its flight view, when the reader
    # may read the run (a steward asked to decide it may).
    field :review_stage do
      label "Review"
      source [:review_run, :stage_label]
      link :review_run
    end

    # Blank on a pair drawn for a random check (`AshEnterprise.Mdm.Audit`): its
    # steward decides on the records alone, so neither the score nor its
    # receipt is shown.
    field :shown_score do
      label "Score"
      receipt true
    end

    field :audit_text do
      label "Random check"
    end

    field :waiting_since do
      label "Waiting since"
    end

    field :staged_name do
      label "Name (staged)"
    end

    field :golden_name do
      label "Name (golden)"
    end

    field :name_survivor do
      label "Name kept on confirm"
    end

    field :staged_email do
      label "Email (staged)"
    end

    field :golden_email do
      label "Email (golden)"
    end

    field :email_survivor do
      label "Email kept on confirm"
    end

    field :explanation_text do
      label "Why it matched"
    end

    field :second_opinion_text do
      label "Model's second opinion"
    end
  end
end
