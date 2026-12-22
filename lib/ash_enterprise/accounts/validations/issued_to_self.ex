defmodule AshEnterprise.Accounts.Validations.IssuedToSelf do
  @moduledoc """
  A person issues an API key only for themselves.

  A key signs in as its owner, and its plaintext is returned to whoever issued it, so the
  two are the same person whatever role the issuer holds, the platform operator's included.
  Anyone else named is refused in the same words, whether they are a colleague, a person of
  another organization or nobody, and no row is read to say so.

  ## Who may issue

    * A person acting as themselves, naming themselves, with the grant to issue.
    * The platform's own machinery: a privileged system actor, and a write with no actor (a
      seed, the operated tenant's preparation). It may name anyone.

  Nobody else. Someone acting as another person (`AshPlatform.Attribution.acting_as/2`)
  issues no key at all: one for the person they act as would outlive the session that allowed
  it, and one for themselves would rest on a grant that is not theirs. An automation principal
  runs a person's work and is not that person, so it issues none either.

  ## Why it is not a policy

  The grants say who may issue keys, and they only add. This is about what the write says, so
  it is a validation, as `AshEnterprise.Accounts.Validations.NotSelf` and the terms of a
  break-glass approval are. It also holds for a call made in a person's name with
  authorization off, and it reads nothing but the actor and the changeset.
  """

  use Ash.Resource.Validation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Accounts.User
  alias AshPlatform.{Attribution, SystemActor}

  @impl true
  def validate(_changeset, _opts, %{actor: nil}), do: :ok

  def validate(_changeset, _opts, %{actor: %SystemActor{} = actor}) do
    if SystemActor.privileged?(actor), do: :ok, else: refuse()
  end

  def validate(changeset, _opts, %{actor: %User{id: id} = actor}) do
    cond do
      Attribution.on_behalf?(actor) ->
        {:error,
         field: :user_id,
         message:
           dgettext_noop("errors", "an API key cannot be issued while acting as someone else")}

      is_binary(id) and Ash.Changeset.get_attribute(changeset, :user_id) == id ->
        :ok

      true ->
        refuse()
    end
  end

  def validate(_changeset, _opts, _context), do: refuse()

  defp refuse do
    {:error,
     field: :user_id,
     message:
       dgettext_noop("errors", "must be you: a person issues an API key only for themselves")}
  end
end
