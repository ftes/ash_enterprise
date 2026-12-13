defmodule AshEnterprise.Security.Validations.BreakGlassTerms do
  @moduledoc """
  The terms a break-glass session must meet before a row exists:

    * the operator is a person (the actor) acting as themselves, not an impersonating
      actor, and is not the subject;
    * the approver exists, is active, and is neither the operator nor the subject;
    * the subject exists and is active;
    * the duration is between 1 and `BreakGlassSession.max_minutes/0` minutes.

  The reason's length is the attribute's constraint. A subject or an approver who is not in
  the operator's organization is not looked at here: the base refuses them as it refuses
  nobody's id (`AshEnterprise.Platform.Changes.OwnTenantReferences`).
  """
  use Ash.Resource.Validation

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Platform.Changes.OwnTenantReferences
  alias AshEnterprise.Security.BreakGlassSession

  @impl true
  def validate(changeset, _opts, context) do
    terms = %{
      operator_id: operator_id(context.actor),
      subject_id: Ash.Changeset.get_attribute(changeset, :subject_id),
      approver_id: Ash.Changeset.get_attribute(changeset, :approver_id),
      ours?: &OwnTenantReferences.refers_within_tenant?(changeset, &1, context.actor),
      minutes: Ash.Changeset.get_argument(changeset, :duration_minutes)
    }

    [&parties/1, &approver/1, &activity/1, &duration/1]
    |> Enum.find_value(:ok, & &1.(terms))
  end

  defp parties(%{operator_id: nil}), do: error(:operator_id, "must be a person")

  defp parties(%{operator_id: id, subject_id: id}),
    do: error(:subject_id, "cannot be the operator")

  defp parties(_), do: nil

  defp approver(%{approver_id: nil}), do: error(:approver_id, "is required")

  defp approver(%{approver_id: id, operator_id: operator, subject_id: subject})
       when id in [operator, subject],
       do: error(:approver_id, "must be someone other than the operator and the subject")

  defp approver(_), do: nil

  defp activity(%{subject_id: subject, approver_id: approver, ours?: ours?}) do
    cond do
      ours?.(:subject_id) and not active?(subject) ->
        error(:subject_id, "must be an active user")

      ours?.(:approver_id) and not active?(approver) ->
        error(:approver_id, "must be an active user")

      true ->
        nil
    end
  end

  defp duration(%{minutes: minutes}) do
    max = BreakGlassSession.max_minutes()

    if is_integer(minutes) and minutes >= 1 and minutes <= max,
      do: nil,
      else: error(:duration_minutes, "must be between 1 and #{max} minutes")
  end

  defp error(field, message), do: {:error, field: field, message: message}

  # An impersonating actor carries the subject's struct; the person at the keyboard is the
  # operator behind it, so it is no one who can open a session here.
  defp operator_id(actor) do
    if AshPlatform.Attribution.on_behalf?(actor), do: nil, else: actor_id(actor)
  end

  defp actor_id(%User{id: id}), do: id
  defp actor_id(_), do: nil

  defp active?(id) when is_binary(id) do
    match?(
      {:ok, %{lifecycle_status: :active}},
      Ash.get(User, id, authorize?: false, not_found_error?: false)
    )
  end

  defp active?(_), do: false
end
