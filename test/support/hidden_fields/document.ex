defmodule AshEnterprise.Test.HiddenFields.Document do
  @moduledoc false
  # Read-only over `credentialing_licence_documents`: everyone's to read.
  use Ash.Resource,
    domain: AshEnterprise.Test.HiddenFields,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "credentialing_licence_documents"
    repo AshEnterprise.Repo
    migrate? false
  end

  actions do
    defaults [:read]
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
  end

  attributes do
    uuid_primary_key :id
    attribute :organization_id, :uuid, allow_nil?: false
    attribute :title, :string, public?: true
  end

  relationships do
    belongs_to :credential, AshEnterprise.Test.HiddenFields.Credential, public?: true
  end
end
