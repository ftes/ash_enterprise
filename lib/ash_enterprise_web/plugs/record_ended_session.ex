defmodule AshEnterpriseWeb.Plugs.RecordEndedSession do
  @moduledoc """
  Records a browser request whose session has ended.

  `:load_from_session` signs in nobody when the session's token no longer does: the token
  expired, was revoked (signing out elsewhere, a password change, deactivation), or its
  user was deactivated. It drops the token from the session, and the request goes on as
  anonymous; a page that needs a user sends it to sign in. This plug records that refusal
  in the audit chain (`AshEnterprise.Security.AuthenticationAudit`, door `:session`) for
  the user the token names: `:inactive` when that user is deactivated, `:session_ended`
  otherwise. It is what shows, from the deployment's own records, that a deactivated
  person who comes back is turned away. As the token is dropped, each ended session is
  recorded once.

  It is declared twice around `:load_from_session`, which drops the token: `:take` before
  it keeps the session's token, and `:record` after the actor context (which starts the
  request's correlation id) records the refusal when no user was signed in from it. The
  session cookie is signed, so its token is one this deployment issued; only its subject is
  read here. A token that names no user is recorded by nobody, as before.

  `:load_from_session` also signs in nobody when the token could not be checked. That is no
  refusal, and it must not sign the person out: the request ends with 503, nothing is
  recorded, and the session cookie is left as it was (`AshEnterpriseWeb.SessionToken`).
  """

  @behaviour Plug

  import Plug.Conn

  alias AshEnterprise.Security.AuthenticationAudit
  alias AshEnterpriseWeb.SessionToken
  alias AshPlatform.Security.ActorContext.Unavailable

  @session_key "user_token"

  @impl true
  def init(stage) when stage in [:take, :record], do: stage

  @impl true
  def call(conn, :take), do: put_private(conn, :session_token, get_session(conn, @session_key))

  def call(conn, :record) do
    with nil <- conn.assigns[:current_user],
         token when is_binary(token) <- conn.private[:session_token],
         :ok <- SessionToken.ended!(token),
         {:ok, user_id} <- subject_id(token) do
      AuthenticationAudit.session_ended(user_id)
    end

    conn
  rescue
    error in Unavailable ->
      conn
      |> configure_session(ignore: true)
      |> Plug.Conn.WrapperError.reraise(:error, error, __STACKTRACE__)
  end

  # The id of the user the token's subject (`user?id=<uuid>`) names.
  defp subject_id(token) do
    with {:ok, %{"sub" => subject}} <- AshAuthentication.Jwt.peek(token),
         %URI{query: query} when is_binary(query) <- URI.parse(subject) do
      Ecto.UUID.cast(URI.decode_query(query)["id"])
    else
      _none -> :error
    end
  end
end
