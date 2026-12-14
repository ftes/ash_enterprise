defmodule AshEnterpriseWeb.A2ui.AttentionUI do
  @moduledoc """
  Attention: what needs someone, worst first (ADR 0092, `AshEnterprise.Attention`).

  The same read as the badge in the context band, as the person, so the two agree. The list
  opens on what nobody has taken; the other modes are its presets. Nothing is changed here:
  a row links to where its record is decided.

  The colour of a severity is the only colour on the page, and it is drawn with its word. A
  source that could not be read, or that had more than the bound, is a row, so neither can be
  missed by someone who reads only the list.

  Served at `/app/attention`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Attention.Item
    surface_id "attention"
    title "Attention"
    record_label "item"

    query :modes do
      page_size 25
      max_page_size 100
      default_preset :waiting
      # The read's own order, which is total (`AshEnterprise.Attention.Scale.sort/1`). It has
      # to be sortable too: the page sends the sort back with every change of view.
      sortable [:position]
      default_sort position: :asc
      apply_on_change true

      empty_state title: "Nothing waits here",
                  message: "Everything you may read was read."

      # ADR 0092's `unacked` mode. A view is labelled by its preset's name, so the name is the
      # word for a person.
      preset :waiting do
        read_action :unacked
      end

      preset :all do
        read_action :all
      end

      preset :blocked do
        read_action :blocked
      end

      preset :rectified do
        read_action :rectified
      end

      preset :shelved do
        read_action :shelved

        empty_state title: "Nothing is set aside",
                    message: "A paused agent run would be listed here."
      end
    end

    component :table do
      fields [:title, :severity, :state, :source, :since]
      read_action :unacked
      query :modes

      row_layout do
        title :title
        badge :severity
        badge_text critical: "Critical", warning: "Warning", caution: "Caution"
        badge_tones critical: :danger, warning: :warning, caution: :info
        meta [:state, :source, :since]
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

    field :severity do
      label "Severity"
    end

    field :state do
      label "State"
    end

    field :source do
      label "From"
    end

    field :since do
      label "Since"
    end
  end
end
