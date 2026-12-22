defmodule AshEnterpriseWeb.A2ui.CertificationReviewUI do
  @moduledoc """
  Release review (JRN-91): the review items of the certification candidates still in
  review or being signed (`AshEnterprise.Quality.CertificationReviewItem.review_queue`),
  one card per item, for the people who hold the QA role.

  Each card shows what the criterion claims there, the model's verdict, its band and its
  written reason, the observation with its figure (a review citation that opens the
  figure, served by `AshEnterpriseWeb.CertificationFigureController`), and, folded, each
  atom the model cited, with a link to a cited figure. Each row carries its record id as
  `data-a2ui-row-id`, so an item is addressed the same way on every render.

  Three buttons decide an item, with an optional reason: **Admit** (the criterion holds
  there), **Reject** (it does not) and **Cannot tell**. Each runs the item's own action
  as the clicking person (`admit`, `reject`, `cannot_tell`), which refuses anyone without
  the QA role, a decided item, a superseded candidate and a candidate whose signing has
  started. `visible_when` only hides a button an item no longer offers. A model's
  `supports` reaches a verdict only through one of these decisions.

  Served at `/app/certification/review`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Quality.CertificationReviewItem
    surface_id "certification_review"
    title "Release review"
    record_label "review item"

    component :table, :items do
      fields [
        :claim,
        :model_verdict,
        :criterion,
        :kind,
        :observation,
        :locale,
        :band,
        :model_reason,
        :decision,
        :decision_reason,
        :cited_evidence
      ]

      read_action :review_queue
      row_actions [:admit, :reject, :cannot_tell]
      display :cards

      row_layout do
        title :claim
        badge :model_verdict

        meta [
          :criterion,
          :kind,
          :observation,
          :locale,
          :band,
          :model_reason,
          :decision,
          :decision_reason
        ]

        expand [:cited_evidence]
        expand_label "Cited evidence"
      end
    end

    action :admit do
      label "Admit"
      visible_when decidable: true
      prompt_fields [:reason]
      prompt_title "Admit: the criterion holds here"
      refreshes [:items]
    end

    action :reject do
      label "Reject"
      tone :danger
      visible_when decidable: true
      prompt_fields [:reason]
      prompt_title "Reject: the criterion does not hold here"
      refreshes [:items]
    end

    action :cannot_tell do
      label "Cannot tell"
      visible_when decidable: true
      prompt_fields [:reason]
      prompt_title "Cannot tell: the evidence does not say"
      refreshes [:items]
    end

    field :claim do
      label "What it claims"
    end

    field :model_verdict do
      label "Model's verdict"
    end

    field :criterion do
      label "Criterion"
    end

    field :kind do
      label "Kind"
    end

    field :observation do
      label "Observation"
      review :figure_review
    end

    field :locale do
      label "Language"
    end

    field :band do
      label "Band"
    end

    field :model_reason do
      label "Model's reason"
    end

    field :decision do
      label "Decision"
    end

    field :decision_reason do
      label "Reviewer's reason"
    end

    field :cited_evidence do
      label "Cited evidence"
      pairs true
    end
  end
end
