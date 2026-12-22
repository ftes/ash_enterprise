defmodule AshEnterprise.Accounts.PlacementUnit do
  @moduledoc """
  A business unit a person may be placed in, named with its organization, for the platform
  operator placing somebody who is in none (`AshEnterpriseWeb.A2ui.PlacementUI`).

  The operator belongs to one organization and reads only its business units. To place a
  person they have to name a unit of any organization, so this says which there are: a label
  and an id, and nothing else of the unit or the organization. It has no table. Each row is
  read from `AshEnterprise.Accounts.BusinessUnit` when it is asked for
  (`AshEnterprise.Accounts.Preparations.PlacementUnits`).

  ## Who may read it

  The platform operator (`AshEnterprise.Security.Checks.PlatformOperator`), and nobody else.
  It does not take the inherited grant union: a grant on it would show an organization's
  administrator the other organizations, and no role should be able to hold one.

  Reading it places nobody. `AshEnterprise.Accounts.User`'s `assign_to_business_unit` does,
  under its own policies and checks.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Accounts,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    policies?: false

  # A read that is refused says so: an empty list would say there is no unit.
  policies do
    default_access_type :strict

    policy always() do
      authorize_if AshEnterprise.Security.Checks.PlatformOperator
    end
  end

  attributes do
    attribute :id, :uuid do
      primary_key? true
      allow_nil? false
      public? true
      description "The business unit's id."
    end

    attribute :label, :string do
      allow_nil? false
      public? true

      description "The organization, then the units down to this one: \"Example Corp / Engineering\"."
    end
  end

  actions do
    read :read do
      primary? true
      description "Every business unit a person may be placed in, of every organization."
      prepare AshEnterprise.Accounts.Preparations.PlacementUnits
    end
  end
end
