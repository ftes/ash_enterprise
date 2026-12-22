defmodule AshEnterpriseWeb.SessionToken do
  @moduledoc """
  Whether a session token still signs its user in.

  AshAuthentication answers a token it could not check, because the database did not
  answer, the way it answers one that has ended: with nobody. A page that took that at its
  word would send the person to sign in, and drop their session, for a trouble that was
  never theirs. So `live?/1` answers only what it could read, and raises
  `AshPlatform.Security.ActorContext.Unavailable` otherwise; a request then ends with 503
  and the session is kept.

  It never says yes where AshAuthentication says no.
  """

  alias AshAuthentication.{Info, Jwt, TokenResource}
  alias AshEnterprise.Security.ActorContext
  alias AshPlatform.Security.ActorContext.Unavailable

  @otp_app :ash_enterprise

  @doc """
  Whether `token` still signs its user in, as a new request would check it: it verifies, it
  is still stored for sign-in (not revoked, as deactivation and a password change revoke
  it), and its subject is still a user who may sign in.

  Raises `AshPlatform.Security.ActorContext.Unavailable` when that could not be read.
  """
  @spec live?(String.t()) :: boolean()
  def live?(token) when is_binary(token) do
    case Jwt.verify(token, @otp_app) do
      # A token one person acts for another with signs nobody in (as in AshAuthentication).
      {:ok, %{"act" => _actor}, _resource} ->
        false

      {:ok, %{"sub" => subject, "jti" => jti}, resource} ->
        stored?(jti, resource) and signs_in?(subject, resource)

      _refused ->
        revocation_read!(token)
        false
    end
  end

  @doc """
  `:ok` when `token`, which signed nobody in, has really ended. Raises
  `AshPlatform.Security.ActorContext.Unavailable` when that could not be read, and when the
  token is good after all: whoever it names was not found by a read that failed.
  """
  @spec ended!(String.t()) :: :ok
  def ended!(token) do
    if live?(token) do
      raise Unavailable,
        resource: AshEnterprise.Accounts.User,
        error: RuntimeError.exception("the session is good, but its user was not loaded")
    end

    :ok
  end

  defp stored?(jti, resource) do
    tokens = Info.authentication_tokens_token_resource!(resource)

    case TokenResource.Actions.get_token(tokens, %{"jti" => jti, "purpose" => "user"}) do
      {:ok, [_stored]} -> true
      {:ok, _none} -> false
      {:error, error} -> not_found(error, tokens)
    end
  end

  defp signs_in?(subject, resource) do
    case AshAuthentication.subject_to_user(subject, resource) do
      {:ok, _user} -> true
      {:error, error} -> not_found(error, resource)
    end
  end

  defp not_found(error, resource) do
    ActorContext.ensure_readable!(error, resource)
    false
  end

  # `Jwt.verify/2` also refuses a token whose revocation it could not read. A genuine,
  # unexpired token is refused only for its revocation, and one that is revoked is no longer
  # stored for sign-in. So one that still is was refused by a read that failed.
  defp revocation_read!(token) do
    with {:ok, resource} <- Jwt.token_to_resource(token, @otp_app),
         {:ok, %{"jti" => jti}} <- genuine(token, resource),
         true <- stored?(jti, resource) do
      raise Unavailable,
        resource: Info.authentication_tokens_token_resource!(resource),
        error: RuntimeError.exception("the token's revocation could not be read")
    end
  end

  # Everything AshAuthentication checks of a token without the database.
  defp genuine(token, resource) do
    checks = resource |> Jwt.Config.default_claims([]) |> Map.delete("jti")

    with {:ok, claims} <- Joken.verify(token, Jwt.Config.token_signer(resource)),
         do: Joken.validate(checks, claims, resource)
  end
end
