defmodule AshEnterpriseWeb.A2ui.PlacementUI do
  @moduledoc """
  The people who are in no business unit, oldest wait first, and placing one of them in a
  unit of an organization. For the platform operator only.

  Somebody who registers belongs to no organization until they are placed, so no
  organization's administrator sees them (`AshEnterprise.Security.Checks.UnplacedPeople`).
  Nobody who is not the operator has the page, its menu entry or its rows: the door
  (`AshEnterprise.Surfaces.Doors`, `:platform_operator`) and the policies of
  `AshEnterprise.Accounts.User` ask the same question.

  "Place" runs `AshEnterprise.Accounts.User`'s `assign_to_business_unit` as the operator. The
  units it offers are every organization's, each named with its organization
  (`AshEnterprise.Accounts.PlacementUnit`). Placing gives no role: the organization's
  administrator does that. Once placed, the person is that organization's and leaves the list.

  Served at `/app/placement`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Accounts.User
    surface_id "placement"
    title "People to place"
    record_label "person"

    query :waiting do
      search_fields [:email]
      sortable [:waiting_since, :email]
      default_sort waiting_since: :asc
      page_size 25

      empty_state title: "Nobody is waiting",
                  message: "Everybody who registered is in a business unit."
    end

    component :table do
      fields [:email, :waiting_since]
      read_action :unplaced
      query :waiting
      row_actions [:assign_to_business_unit]
    end

    action :assign_to_business_unit do
      label "Place"
      prompt_title "Place in a business unit"
      prompt_fields [:owning_business_unit_id]
    end

    field :waiting_since do
      label "Waiting since"
      format :date
    end

    field :owning_business_unit_id do
      label "Business unit"
      relationship :placement_units
      option_label :label
      option_search [:label]
    end
  end
end
