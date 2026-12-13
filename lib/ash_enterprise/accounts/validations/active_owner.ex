defmodule AshEnterprise.Accounts.Validations.ActiveOwner do
  @moduledoc """
  The user a record is being issued to must exist and be `:active`.

  One who is not in the actor's organization is not looked at: the base refuses them as it
  refuses nobody's id (`AshEnterprise.Platform.Changes.OwnTenantReferences`), and whether
  they are active is not the actor's to learn.
  """
  use Ash.Resource.Validation

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Platform.Changes.OwnTenantReferences

  @impl true
  def validate(changeset, _opts, context) do
    if OwnTenantReferences.refers_within_tenant?(changeset, :user_id, context.actor),
      do: active(changeset),
      else: :ok
  end

  defp active(changeset) do
    with user_id when is_binary(user_id) <- Ash.Changeset.get_attribute(changeset, :user_id),
         {:ok, %{lifecycle_status: :active}} <-
           Ash.get(User, user_id, authorize?: false, not_found_error?: false) do
      :ok
    else
      _ -> {:error, field: :user_id, message: "must be an active user"}
    end
  end
end
