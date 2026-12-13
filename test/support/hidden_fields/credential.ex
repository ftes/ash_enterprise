defmodule AshEnterprise.Test.HiddenFields.Credential do
  @moduledoc false
  # Read-only over `credentialing_credentials`. The number and the expiry date are an
  # administrator's to see, and the row of a `:certification` nobody else's to read.
  use Ash.Resource,
    domain: AshEnterprise.Test.HiddenFields,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "credentialing_credentials"
    repo AshEnterprise.Repo
    migrate? false
  end

  field_policies do
    field_policy [:number, :expires_on] do
      authorize_if actor_attribute_equals(:role, :admin)
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read]
  end

  policies do
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :admin)
      authorize_if expr(kind != "certification")
    end
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
  end

  attributes do
    uuid_primary_key :id
    attribute :organization_id, :uuid, allow_nil?: false
    attribute :kind, :string, public?: true
    attribute :number, :string, public?: true
    attribute :expires_on, :date, public?: true
  end
end
