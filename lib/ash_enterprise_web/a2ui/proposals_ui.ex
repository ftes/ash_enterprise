defmodule AshEnterpriseWeb.A2ui.ProposalsUI do
  @moduledoc """
  Proposals: what somebody or something proposed that waits for a person's decision, across
  the places that hold proposals, oldest first (`AshEnterprise.Attention.Proposal`).

  Read only. A row links to the page where its record is decided; one with no link has no
  page of its own that the reader may open. Colour marks only what is out of date or not
  known, and is drawn with its word.

  Above the tasks on `/app/approvals`, which are among them, behind the `ont_proposals` flag.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Attention.Proposal
    surface_id "proposals"
    title "Proposals"
    record_label "proposal"

    query :waiting do
      filters [:kind, :standing, :decide]
      sortable [:position]
      default_sort position: :asc
      page_size 5
      max_page_size 100

      empty_state title: "No proposals wait",
                  message: "Nothing you may read is waiting for a decision."
    end

    component :table do
      heading "Proposals"

      description "What waits for a decision, wherever it is kept. Each is decided on its own page."

      fields [:title, :standing, :kind, :decide, :posture, :basis, :at]
      read_action :waiting
      query :waiting

      row_layout do
        title :title
        badge :standing

        badge_text current: "Up to date",
                   stale: "Out of date",
                   unknown: "Not known",
                   on_decision: "Checked when decided"

        badge_tones current: :neutral, stale: :warning, unknown: :warning, on_decision: :neutral
        meta [:kind, :decide, :posture, :basis, :at]
        columns 3
      end

      row_link do
        label "Open"
        href :href
      end
    end

    field :title do
      label "What"
    end

    field :standing do
      label "Still current"
    end

    field :kind do
      label "Kind"
    end

    field :decide do
      label "Who may decide"
    end

    field :posture do
      label "Approvals here"
    end

    field :basis do
      label "Rests on"
    end

    field :at do
      label "Since"
    end
  end
end
