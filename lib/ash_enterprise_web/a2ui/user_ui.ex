defmodule AshEnterpriseWeb.A2ui.UserUI do
  @moduledoc """
  A2UI surface for users.

  ## Why this is a standalone module

  `AshA2ui.Standalone` with `for_resource` keeps the UI declaration *out* of
  `AshEnterprise.Accounts.User`. That is a deliberate architectural boundary,
  not a style preference:

    * `ash_a2ui` is tier 3 in `docs/manifesto/06-reversibility.md` — unpublished,
      SHA-pinned, pre-1.0. Inline `a2ui do ... end` blocks would make the domain
      layer depend on it, and removing it would mean editing every resource.
      Here, removing it is deleting this directory.
    * Resources generated from the CDM corpus stay regenerable, because the
      generator never has to preserve hand-written UI metadata.

  ## Server-enforced query surface

  The `query` block is an allowlist, not a hint. A model cannot sort by a column
  it should not know exists, filter on one that was never published, or ask for a
  page size that would exhaust the server — the DSL bounds all three before any
  input reaches the data layer.

  Note the fields chosen: no `hashed_password`, and nothing from the token store.
  Field selection here is a security decision as much as a design one.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Accounts.User
    surface_id "users"
    title "Users"
    record_label("user")

    # A user opens in detail: the target of every "who" link (decided by,
    # opened by, a team's administrator, a user's manager).
    context :user do
      resource AshEnterprise.Accounts.User
      picker false
    end

    query :default do
      search_fields [:email]
      sortable [:email, :created_on]
      default_sort created_on: :desc
      page_size 25
    end

    component :table do
      # A narrow column beside its record: the grid stays a grid (ADR 0091,
      # display :compact) — one-line rows, the leading columns that fit.
      display :compact
      # Only PUBLIC attributes may appear here -- the DSL verifies this at
      # compile time and lists the valid alternatives, which is how
      # `confirmed_at` (private) was caught rather than shipping as a blank
      # column. Field selection on a user surface is a security decision:
      # `hashed_password` is private for exactly this reason.
      # `lifecycle_status`, not `state_code`. Both describe the same thing, but
      # `lifecycle_status` is the canonical atom the state machine actually
      # manages, while `state_code` is a *derived* integer that exists for
      # Dataverse interop -- so the surface was rendering a bare "0" where it
      # meant "Active". Badging an atom also reads correctly without a
      # translation table, since unmatched values humanize.
      fields [:email, :lifecycle_status, :created_on]
      read_action :read
      query :default
      select_context :user

      # Offboarding: the lifecycle's own transitions, each offered only on the rows
      # it applies to. Deactivating revokes the person's tokens, so an open session
      # of theirs is sent to sign in on its next event or navigation
      # (`AshEnterpriseWeb.LiveUserAuth`); nobody is disconnected at once.
      row_actions [:deactivate, :activate]

      # A CSV of the users the reader can read (ash_a2ui's export), the columns the
      # table shows and nothing else.
      export do
        filename "users.csv"
        columns [:email, :lifecycle_status, :created_on]
        column_select true
      end

      # Flat rows carry no `weight`, so each cell is content-sized and nothing
      # lines up between rows. This is the only encoder path that emits weights.
      row_layout do
        title :email
        badge :lifecycle_status
        meta [:created_on]
        columns 1
      end
    end

    # Asked first: deactivating a person ends their access. `activate` undoes it, so
    # the dialog does not say it cannot be undone. Deactivating oneself is refused
    # (`AshEnterprise.Accounts.Validations.NotSelf`).
    action :deactivate do
      confirm :destructive
      visible_when lifecycle_status: :active
    end

    action :activate do
      visible_when lifecycle_status: :inactive
    end

    component :detail, :user_detail do
      context :user
      no_record_text "Choose a user to see them here."
      fields [:email, :lifecycle_status, :created_on, :manager, :reports]
    end

    # Record inspector (ADR 0091): the detail sits beside the list, not below
    # it. Selecting a row puts the person in the address; at phone width the
    # selection activates the record tab, and the list tab returns.
    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:user]

      column :record,
        weight: 2,
        min: 320,
        expanded: true,
        components: [:user_detail],
        label: "Record"
    end

    field :manager do
      label "Manager"
      link :manager
      link_label :email
    end

    field :reports do
      label "Direct reports"
      links :direct_reports
      link_label :email
    end

    field :created_on do
      label "Created"
      # Otherwise: 2026-08-15T04:34:42.905134Z, microseconds and all.
      format :date
    end
  end
end
